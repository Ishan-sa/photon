"""SCUNet (Zhang et al., Apache-2.0, github.com/cszn/SCUNet) rewritten for Core ML conversion.

Same weights and maths as the reference network_scunet.py, laid out for tracing at a fixed tile
size: NCHW throughout, rank <= 5 reshapes, the shifted-window mask and relative position bias
folded into one constant per block, roll as slice + concat.

Usage: python -I scunet_coreml.py <weights.pth> <out.mlpackage> [tile]
"""
import sys
import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

WS = 8


def roll2(x, s, h, w):
    # torch.roll(x, (s, s), dims=(2, 3)) for s possibly negative (h, w: the fixed tile's size)
    s1 = s % h
    s2 = s % w
    if s1:
        x = torch.cat([x[:, :, h - s1:, :], x[:, :, :h - s1, :]], dim=2)
    if s2:
        x = torch.cat([x[:, :, :, w - s2:], x[:, :, :, :w - s2]], dim=3)
    return x


def shift_terms(hw, ww, p, shift, value):
    """The shifted-window attention mask as two small terms added by broadcasting: windows in the
    last row of windows mask query/key pairs on different sides of row `p - shift`, windows in the
    last column the same for columns. (A full [windows, 64, 64] constant per block would make the
    model hundreds of MB.) Both sides masked adds the value twice, which softmax treats the same."""
    s = p - shift
    idx = torch.arange(p * p)
    r = idx // p < s
    c = idx % p < s
    rowpat = (r[:, None] != r[None, :]).float() * value          # 64 x 64
    colpat = (c[:, None] != c[None, :]).float() * value
    row = torch.zeros(hw, 1, 1, p * p, p * p)
    row[-1, 0, 0] = rowpat
    col = torch.zeros(1, ww, 1, p * p, p * p)
    col[0, -1, 0] = colpat
    return row, col


class LN2d(nn.Module):
    """LayerNorm over channels of an NCHW tensor (nn.LayerNorm on channels-last)."""

    def __init__(self, c):
        super().__init__()
        self.weight = nn.Parameter(torch.ones(c))
        self.bias = nn.Parameter(torch.zeros(c))

    def forward(self, x):
        m = x.mean(dim=1, keepdim=True)
        d = x - m
        v = (d * d).mean(dim=1, keepdim=True)
        return d * torch.rsqrt(v + 1e-5) * self.weight.view(1, -1, 1, 1) + self.bias.view(1, -1, 1, 1)


class WMSA(nn.Module):
    def __init__(self, dim, head_dim, shifted, h, w):
        super().__init__()
        self.dim, self.hd, self.nh = dim, head_dim, dim // head_dim
        self.shifted = shifted
        self.h, self.w = h, w
        self.qkv = nn.Conv2d(dim, 3 * dim, 1)
        self.proj = nn.Conv2d(dim, dim, 1)
        self.relative_position_params = nn.Parameter(torch.zeros(self.nh, 2 * WS - 1, 2 * WS - 1))
        self.register_buffer("bias", torch.zeros(1), persistent=False)

    def build_bias(self):
        p = WS
        cord = torch.tensor(np.array([[i, j] for i in range(p) for j in range(p)]))
        rel = cord[:, None, :] - cord[None, :, :] + p - 1
        rp = self.relative_position_params.detach()[:, rel[:, :, 0].long(), rel[:, :, 1].long()]  # nh,64,64
        self.bias = rp[None]                                                    # 1, nh, 64, 64
        if self.shifted:
            self.row, self.col = shift_terms(self.h // p, self.w // p, p, p // 2, -1e4)

    def forward(self, x):
        p, nh, hd, c = WS, self.nh, self.hd, self.dim
        h, w = self.h, self.w
        if self.shifted:
            x = roll2(x, -(p // 2), h, w)
        qkv = self.qkv(x)  # 1, 3c, h, w
        t = qkv.reshape(3 * c, h // p, p, w // p, p).permute(1, 3, 2, 4, 0).reshape((h // p) * (w // p), p * p, 3 * c)
        t = t.reshape(-1, p * p, 3 * nh, hd).permute(0, 2, 1, 3)  # nW, 3nh, 64, hd
        q, k, v = t[:, :nh], t[:, nh:2 * nh], t[:, 2 * nh:]
        sim = torch.matmul(q, k.transpose(2, 3)) * (hd ** -0.5) + self.bias
        if self.shifted:
            hw, ww = h // p, w // p
            sim = (sim.reshape(hw, ww, nh, p * p, p * p) + self.row + self.col).reshape(hw * ww, nh, p * p, p * p)
        a = torch.softmax(sim, dim=-1)
        o = torch.matmul(a, v)  # nW, nh, 64, hd
        o = o.permute(0, 2, 1, 3).reshape(h // p, w // p, p, p, c)
        o = o.permute(4, 0, 2, 1, 3).reshape(1, c, h, w)
        o = self.proj(o)
        if self.shifted:
            o = roll2(o, p // 2, h, w)
        return o


class Block(nn.Module):
    def __init__(self, dim, head_dim, shifted, h, w):
        super().__init__()
        self.ln1 = LN2d(dim)
        self.msa = WMSA(dim, head_dim, shifted, h, w)
        self.ln2 = LN2d(dim)
        self.fc1 = nn.Conv2d(dim, 4 * dim, 1)
        self.fc2 = nn.Conv2d(4 * dim, dim, 1)

    def forward(self, x):
        x = x + self.msa(self.ln1(x))
        return x + self.fc2(F.gelu(self.fc1(self.ln2(x))))


class ConvTransBlock(nn.Module):
    def __init__(self, conv_dim, trans_dim, shifted, h, w):
        super().__init__()
        self.cd, self.td = conv_dim, trans_dim
        self.trans_block = Block(trans_dim, 32, shifted, h, w)
        self.conv1_1 = nn.Conv2d(conv_dim + trans_dim, conv_dim + trans_dim, 1)
        self.conv1_2 = nn.Conv2d(conv_dim + trans_dim, conv_dim + trans_dim, 1)
        self.conv_block = nn.Sequential(nn.Conv2d(conv_dim, conv_dim, 3, 1, 1, bias=False), nn.ReLU(),
                                        nn.Conv2d(conv_dim, conv_dim, 3, 1, 1, bias=False))

    def forward(self, x):
        y = self.conv1_1(x)
        cx, tx = y[:, :self.cd], y[:, self.cd:]
        cx = self.conv_block(cx) + cx
        tx = self.trans_block(tx)
        return x + self.conv1_2(torch.cat((cx, tx), dim=1))


class SCUNet(nn.Module):
    def __init__(self, tile, config=(4, 4, 4, 4, 4, 4, 4), dim=64):
        super().__init__()
        r = tile
        # input_resolution <= window size makes every block a plain window block; tile >= 64*... keeps shifts
        def blocks(n, d, res):
            return [ConvTransBlock(d, d, bool(i % 2) and res > WS, res, res) for i in range(n)]
        self.m_head = nn.Sequential(nn.Conv2d(3, dim, 3, 1, 1, bias=False))
        self.m_down1 = nn.Sequential(*blocks(config[0], dim // 2, r), nn.Conv2d(dim, 2 * dim, 2, 2, 0, bias=False))
        self.m_down2 = nn.Sequential(*blocks(config[1], dim, r // 2), nn.Conv2d(2 * dim, 4 * dim, 2, 2, 0, bias=False))
        self.m_down3 = nn.Sequential(*blocks(config[2], 2 * dim, r // 4), nn.Conv2d(4 * dim, 8 * dim, 2, 2, 0, bias=False))
        self.m_body = nn.Sequential(*blocks(config[3], 4 * dim, r // 8))
        self.m_up3 = nn.Sequential(nn.ConvTranspose2d(8 * dim, 4 * dim, 2, 2, 0, bias=False), *blocks(config[4], 2 * dim, r // 4))
        self.m_up2 = nn.Sequential(nn.ConvTranspose2d(4 * dim, 2 * dim, 2, 2, 0, bias=False), *blocks(config[5], dim, r // 2))
        self.m_up1 = nn.Sequential(nn.ConvTranspose2d(2 * dim, dim, 2, 2, 0, bias=False), *blocks(config[6], dim // 2, r))
        self.m_tail = nn.Sequential(nn.Conv2d(dim, 3, 3, 1, 1, bias=False))

    def forward(self, x0):
        x1 = self.m_head(x0)
        x2 = self.m_down1(x1)
        x3 = self.m_down2(x2)
        x4 = self.m_down3(x3)
        x = self.m_body(x4)
        x = self.m_up3(x + x4)
        x = self.m_up2(x + x3)
        x = self.m_up1(x + x2)
        return self.m_tail(x + x1)


def load(net, sd):
    """Maps the reference checkpoint (Linear layers, channels-last) onto this layout."""
    out = {}
    for k, v in sd.items():
        k2 = k
        if ".msa.embedding_layer." in k:
            k2 = k.replace("embedding_layer", "qkv")
        elif ".msa.linear." in k:
            k2 = k.replace("msa.linear", "msa.proj")
        elif ".mlp.0." in k:
            k2 = k.replace("mlp.0", "fc1")
        elif ".mlp.2." in k:
            k2 = k.replace("mlp.2", "fc2")
        if k2.endswith(".weight") and v.dim() == 2:
            v = v[:, :, None, None]
        out[k2] = v
    missing, unexpected = net.load_state_dict(out, strict=False)
    missing = [m for m in missing if not m.endswith(".bias") or "msa.bias" not in m]
    assert not unexpected, unexpected
    assert not [m for m in missing if "msa.bias" not in m], missing
    for m in net.modules():
        if isinstance(m, WMSA):
            m.build_bias()


def main():
    weights, out = sys.argv[1], sys.argv[2]
    tile = int(sys.argv[3]) if len(sys.argv) > 3 else 256
    import coremltools as ct
    sd = torch.load(weights, map_location="cpu", weights_only=True)
    net = SCUNet(tile).eval()
    load(net, sd)
    x = torch.rand(1, 3, tile, tile)
    with torch.no_grad():
        traced = torch.jit.trace(net, x)
    m = ct.convert(traced, inputs=[ct.TensorType(name="input", shape=x.shape)],
                   outputs=[ct.TensorType(name="output")],
                   minimum_deployment_target=ct.target.macOS15,
                   compute_precision=ct.precision.FLOAT16, convert_to="mlprogram")
    m.short_description = "SCUNet real-image denoiser (scunet_color_real_psnr), sRGB 0-1 in and out, %dx%d tiles" % (tile, tile)
    m.author = "Kai Zhang et al. (SCUNet, Apache-2.0); Core ML conversion for Photon"
    m.license = "Apache-2.0"
    m.save(out)
    print("saved", out)


if __name__ == "__main__":
    main()
