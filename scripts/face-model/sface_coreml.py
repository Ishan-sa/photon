"""Rebuilds SFace (OpenCV Zoo's face_recognition_sface_2021dec.onnx) in PyTorch and converts it to Core ML.

    python -I sface_coreml.py face_recognition_sface_2021dec.onnx SFace.mlpackage

The .onnx file is only read as data: a small reader of its protobuf format below, no onnx package and no code from the file.
"""
import struct
import sys

import numpy as np
import torch
import torch.nn.functional as F


# ---- the parts of ONNX's protobuf format that are needed

def varint(b, i):
    n = s = 0
    while True:
        c = b[i]
        i += 1
        n |= (c & 127) << s
        if c < 128:
            return n, i
        s += 7


def fields(b):
    """(number, wire type, value) of each field of a message."""
    i = 0
    while i < len(b):
        key, i = varint(b, i)
        kind = key & 7
        if kind == 0:
            v, i = varint(b, i)
        elif kind == 1:
            v, i = b[i:i + 8], i + 8
        elif kind == 2:
            n, i = varint(b, i)
            v, i = b[i:i + n], i + n
        elif kind == 5:
            v, i = b[i:i + 4], i + 4
        else:
            raise ValueError(f"wire type {kind}")
        yield key >> 3, kind, v


def signed(n):
    return n - (1 << 64) if n >> 63 else n


def ints(kind, v):
    if kind == 0:
        return [signed(v)]
    out, i = [], 0
    while i < len(v):
        n, i = varint(v, i)
        out.append(signed(n))
    return out


def tensor(b):
    dims, kind, raw, name, floats, longs = [], 1, b"", "", b"", []
    for n, w, v in fields(b):
        if n == 1:
            dims += ints(w, v)
        elif n == 2:
            kind = v
        elif n == 4:
            floats += bytes(v)
        elif n == 7:
            longs += ints(w, v)
        elif n == 8:
            name = bytes(v).decode()
        elif n == 9:
            raw = bytes(v)
    if kind == 1:
        a = np.frombuffer(raw or floats, "<f4")
    elif kind == 7:
        a = np.frombuffer(raw, "<i8") if raw else np.array(longs, "<i8")
    else:
        raise ValueError(f"{name}: data type {kind}")
    return name, torch.from_numpy(a.copy()).reshape(dims)


def node(b):
    ins, outs, op, attrs = [], [], "", {}
    for n, w, v in fields(b):
        if n == 1:
            ins.append(bytes(v).decode())
        elif n == 2:
            outs.append(bytes(v).decode())
        elif n == 4:
            op = bytes(v).decode()
        elif n == 5:
            name, val = "", None
            for m, k, x in fields(v):
                if m == 1:
                    name = bytes(x).decode()
                elif m == 2:
                    val = struct.unpack("<f", x)[0]
                elif m == 3:
                    val = signed(x)
                elif m == 4:
                    val = bytes(x).decode(errors="replace")
                elif m == 5:
                    val = tensor(x)[1]
                elif m == 8:
                    val = (val or []) + ints(k, x)
            attrs[name] = val
    return op, ins, outs, attrs


def read(path):
    data = memoryview(open(path, "rb").read())
    graph = next(v for n, _, v in fields(data) if n == 7)
    nodes, weights, inputs, outputs = [], {}, [], []
    for n, _, v in fields(graph):
        if n == 1:
            nodes.append(node(v))
        elif n == 5:
            name, t = tensor(v)
            weights[name] = t
        elif n in (11, 12):
            (inputs if n == 11 else outputs).append(next(bytes(x).decode() for m, _, x in fields(v) if m == 1))
    return nodes, weights, [i for i in inputs if i not in weights], outputs


# ---- the network, run in PyTorch

class Net(torch.nn.Module):
    def __init__(self, path):
        super().__init__()
        self.nodes, weights, (self.input,), (self.output,) = read(path)
        self.names = {n: f"w{i}" for i, n in enumerate(weights)}
        for n, t in weights.items():
            self.register_buffer(self.names[n], t)

    def forward(self, x):
        at = {self.input: x}
        get = lambda n: at[n] if n in at else getattr(self, self.names[n])
        for op, ins, outs, a in self.nodes:
            v = [get(n) for n in ins]
            if op == "Sub":
                y = v[0] - v[1]
            elif op == "Mul":
                y = v[0] * v[1]
            elif op == "Conv":
                p = a["pads"]
                assert p[:2] == p[2:]
                y = F.conv2d(v[0], v[1], v[2] if len(v) > 2 else None, a["strides"], p[:2], a["dilations"], a["group"])
            elif op == "BatchNormalization":
                y = F.batch_norm(v[0], v[3], v[4], v[1], v[2], False, 0.0, a["epsilon"])
            elif op == "PRelu":
                y = F.prelu(v[0], v[1].reshape(-1))
            elif op == "Dropout":
                y = v[0]
            elif op == "Flatten":
                y = v[0].flatten(1)
            elif op == "Gemm":
                assert a.get("transB") == 1 and not a.get("transA") and a["alpha"] == a["beta"] == 1
                y = F.linear(v[0], v[1], v[2])
            else:
                raise ValueError(f"layer {op}")
            at[outs[0]] = y
        return at[self.output]


def main(source, target):
    import coremltools as ct
    from PIL import Image

    net = Net(source).eval()
    x = torch.randint(0, 256, (1, 3, 112, 112)).float()
    with torch.no_grad():
        traced = torch.jit.trace(net, x)
        want = net(x).numpy().ravel()
    model = ct.convert(traced, inputs=[ct.ImageType(name="face", shape=x.shape, color_layout=ct.colorlayout.RGB)], outputs=[ct.TensorType(name="print")],
                       minimum_deployment_target=ct.target.macOS15, compute_precision=ct.precision.FLOAT16)
    model.author = "Yaoyao Zhong et al. (github.com/zhongyy/SFace); ONNX file from OpenCV Zoo"
    model.license = "Apache-2.0"
    model.short_description = "SFace: 128 numbers for an upright 112 × 112 face; the cosine of two faces' numbers says how alike they are."
    model.save(target)
    got = np.asarray(model.predict({"face": Image.fromarray(x[0].permute(1, 2, 0).byte().numpy())})["print"]).ravel()
    cos = float(want @ got / np.linalg.norm(want) / np.linalg.norm(got))
    print(f"Core ML against the original: cosine {cos:.6f}")
    if want.shape != (128,) or cos < 0.999:
        sys.exit("The converted model doesn't answer as the original does.")


if __name__ == "__main__":
    main(*sys.argv[1:3])
