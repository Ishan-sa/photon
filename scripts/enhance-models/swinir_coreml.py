"""SwinIR lightweight x2 (Liang et al., Apache-2.0, github.com/JingyunLiang/SwinIR) rewritten for
Core ML conversion: NCHW, rank <= 5 reshapes, constant attention bias + shift mask per block, roll
as slice + concat, fixed tile size.

Usage: python -I swinir_coreml.py <weights.pth> <out.mlpackage> [tile]
"""
import sys
import torch
import torch.nn as nn
import torch.nn.functional as F

import os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from scunet_coreml import roll2, LN2d  # noqa: E402

WS = 8


class Attn(nn.Module):
    def __init__(self, dim, nh, shift, h, w):
        super().__init__()
        self.dim, self.nh, self.hd, self.shift, self.h, self.w = dim, nh, dim // nh, shift, h, w
        self.qkv = nn.Conv2d(dim, 3 * dim, 1)
        self.proj = nn.Conv2d(dim, dim, 1)
        self.relative_position_bias_table = nn.Parameter(torch.zeros((2 * WS - 1) ** 2, nh))
        self.register_buffer("bias", torch.zeros(1), persistent=False)

    def build_bias(self):
        p = WS
        ch = torch.arange(p)
        coords = torch.stack(torch.meshgrid([ch, ch], indexing="ij")).flatten(1)
        rel = (coords[:, :, None] - coords[:, None, :]).permute(1, 2, 0)
        rel[:, :, 0] += p - 1
        rel[:, :, 1] += p - 1
        rel[:, :, 0] *= 2 * p - 1
        idx = rel.sum(-1)
        b = self.relative_position_bias_table.detach()[idx.view(-1)].view(p * p, p * p, -1).permute(2, 0, 1)[None]
        if self.shift:
            H, W, s = self.h, self.w, self.shift
            img = torch.zeros(H, W)
            cnt = 0
            for hs in (slice(0, -p), slice(-p, -s), slice(-s, None)):
                for wsl in (slice(0, -p), slice(-p, -s), slice(-s, None)):
                    img[hs, wsl] = cnt
                    cnt += 1
            mw = img.view(H // p, p, W // p, p).permute(0, 2, 1, 3).reshape(-1, p * p)
            m = mw[:, None, :] - mw[:, :, None]
            m = torch.where(m != 0, torch.tensor(-100.0), torch.tensor(0.0))
            b = b + m[:, None]
        self.bias = b

    def forward(self, x):
        p, nh, hd, c, h, w = WS, self.nh, self.hd, self.dim, self.h, self.w
        if self.shift:
            x = roll2(x, -self.shift, h, w)
        t = self.qkv(x).reshape(3 * c, h // p, p, w // p, p).permute(1, 3, 2, 4, 0).reshape((h // p) * (w // p), p * p, 3 * c)
        t = t.reshape(-1, p * p, 3 * nh, hd).permute(0, 2, 1, 3)
        q, k, v = t[:, :nh], t[:, nh:2 * nh], t[:, 2 * nh:]
        a = torch.softmax(torch.matmul(q * (hd ** -0.5), k.transpose(2, 3)) + self.bias, dim=-1)
        o = torch.matmul(a, v).permute(0, 2, 1, 3).reshape(h // p, w // p, p, p, c)
        o = self.proj(o.permute(4, 0, 2, 1, 3).reshape(1, c, h, w))
        if self.shift:
            o = roll2(o, self.shift, h, w)
        return o


class STBlock(nn.Module):
    def __init__(self, dim, nh, shift, h, w, ratio=2):
        super().__init__()
        self.norm1 = LN2d(dim)
        self.attn = Attn(dim, nh, shift, h, w)
        self.norm2 = LN2d(dim)
        self.fc1 = nn.Conv2d(dim, dim * ratio, 1)
        self.fc2 = nn.Conv2d(dim * ratio, dim, 1)

    def forward(self, x):
        x = x + self.attn(self.norm1(x))
        return x + self.fc2(F.gelu(self.fc1(self.norm2(x))))


class RSTB(nn.Module):
    def __init__(self, dim, depth, nh, h, w):
        super().__init__()
        self.blocks = nn.ModuleList([STBlock(dim, nh, 0 if i % 2 == 0 else WS // 2, h, w) for i in range(depth)])
        self.conv = nn.Conv2d(dim, dim, 3, 1, 1)

    def forward(self, x):
        y = x
        for b in self.blocks:
            y = b(y)
        return self.conv(y) + x


class SwinIRS(nn.Module):
    def __init__(self, tile, dim=60, depths=(6, 6, 6, 6), heads=(6, 6, 6, 6), scale=2):
        super().__init__()
        self.register_buffer("mean", torch.tensor([0.4488, 0.4371, 0.4040]).view(1, 3, 1, 1), persistent=False)
        self.conv_first = nn.Conv2d(3, dim, 3, 1, 1)
        self.patch_norm = LN2d(dim)
        self.layers = nn.ModuleList([RSTB(dim, d, n, tile, tile) for d, n in zip(depths, heads)])
        self.norm = LN2d(dim)
        self.conv_after_body = nn.Conv2d(dim, dim, 3, 1, 1)
        self.up = nn.Conv2d(dim, 3 * scale * scale, 3, 1, 1)
        self.scale = scale

    def forward(self, x):
        x = x - self.mean
        x = self.conv_first(x)
        y = self.patch_norm(x)
        for l in self.layers:
            y = l(y)
        x = self.conv_after_body(self.norm(y)) + x
        return F.pixel_shuffle(self.up(x), self.scale) + self.mean


def load(net, sd):
    sd = sd.get("params", sd)
    out = {}
    for k, v in sd.items():
        if "relative_position_index" in k or "attn_mask" in k:
            continue
        k2 = k.replace("patch_embed.norm", "patch_norm").replace("upsample.0", "up").replace("residual_group.", "")
        k2 = k2.replace("mlp.fc1", "fc1").replace("mlp.fc2", "fc2")
        if v.dim() == 2 and k2.endswith(".weight"):
            v = v[:, :, None, None]
        out[k2] = v
    missing, unexpected = net.load_state_dict(out, strict=False)
    assert not unexpected, unexpected
    assert not [m for m in missing if not m.endswith("attn.bias")], missing
    for m in net.modules():
        if isinstance(m, Attn):
            m.build_bias()


def main():
    weights, out = sys.argv[1], sys.argv[2]
    tile = int(sys.argv[3]) if len(sys.argv) > 3 else 256
    import coremltools as ct
    net = SwinIRS(tile).eval()
    load(net, torch.load(weights, map_location="cpu", weights_only=True))
    x = torch.rand(1, 3, tile, tile)
    with torch.no_grad():
        traced = torch.jit.trace(net, x)
    m = ct.convert(traced, inputs=[ct.TensorType(name="input", shape=x.shape)], outputs=[ct.TensorType(name="output")],
                   minimum_deployment_target=ct.target.macOS15, compute_precision=ct.precision.FLOAT16,
                   convert_to="mlprogram")
    m.short_description = "SwinIR-S x2 super resolution (002_lightweightSR_DIV2K_s64w8_SwinIR-S_x2), sRGB 0-1, %dx%d tiles in, 2x out" % (tile, tile)
    m.author = "Jingyun Liang et al. (SwinIR, Apache-2.0); Core ML conversion for Photon"
    m.license = "Apache-2.0"
    m.save(out)
    print("saved", out)


if __name__ == "__main__":
    main()
