"""Turns RNNoise's rnnoise_data.c (weights as C arrays) into the binary
weights blob that rnnoise_model_from_buffer() reads (the format of
src/write_weights.c), without the debug float copies (DISABLE_DEBUG_FLOAT).
Reads the C file as text only."""
import re, struct, sys

src, out = sys.argv[1], sys.argv[2]
types = {}
arrays = {}
skip = 0
name = ctype = None
values = []
ctype_fmt = {"float": "f", "int": "i", "opus_int8": "b"}
type_codes = {"WEIGHT_TYPE_float": 0, "WEIGHT_TYPE_int": 1, "WEIGHT_TYPE_qweight": 2, "WEIGHT_TYPE_int8": 3}
order = []
with open(src) as f:
    in_list = False
    for line in f:
        s = line.strip()
        if in_list:
            m = re.match(r'\{"(\w+)",', s)
            if m: order.append(m.group(1))
            continue
        if s.startswith("const WeightArray rnnoise_arrays"):
            in_list = True
            continue
        if name is not None:
            if s.startswith("};"):
                if not skip:
                    arrays[name] = (ctype, values)
                name, values = None, []
            elif not skip:
                values.extend(v for v in s.rstrip(",").split(",") if v.strip())
            continue
        if s.startswith("#ifndef DISABLE_DEBUG_FLOAT"):
            skip += 1; continue
        if s.startswith("#endif /*DISABLE_DEBUG_FLOAT*/"):
            skip -= 1; continue
        m = re.match(r"#define WEIGHTS_(\w+)_TYPE (\w+)", s)
        if m and not skip:
            types[m.group(1)] = type_codes[m.group(2)]
            continue
        m = re.match(r"static const (float|int|opus_int8) (\w+)\[(\d+)\] = \{", s)
        if m:
            ctype, name, n = m.group(1), m.group(2), int(m.group(3))
            values = []
            expected = n
blob = bytearray()
for n in order:
    if n not in arrays:
        continue
    ctype, vals = arrays[n]
    fmt = ctype_fmt[ctype]
    if fmt == "f":
        data = struct.pack("<%df" % len(vals), *[float(v) for v in vals])
    else:
        data = struct.pack("<%d%s" % (len(vals), fmt), *[int(v) for v in vals])
    size = len(data)
    block = (size + 63) // 64 * 64
    nm = n.encode()[:43]
    head = b"DNNw" + struct.pack("<iiii", 0, types[n], size, block) + nm + b"\0" * (44 - len(nm))
    assert len(head) == 64
    blob += head + data + b"\0" * (block - size)
    print(n, ctype, len(vals))
open(out, "wb").write(blob)
print("bytes", len(blob))
