#!/usr/bin/env python3
"""Describe a Mach-O object or archive: fat slices, archive members, and whether a symbol index is present."""
import struct, sys

CPU = {7: "i386", 0x01000007: "x86_64", 12: "arm", 0x0100000C: "arm64", 0x0200000C: "arm64_32"}

def ar(data, tag):
    if not data.startswith(b"!<arch>\n"):
        m = struct.unpack("<I", data[:4])[0] if len(data) >= 4 else 0
        return f"{tag}: not an archive (magic {m:#x}, {len(data)} bytes)"
    off, names = 8, []
    while off + 60 <= len(data):
        h = data[off:off + 60]
        name = h[:16].decode("latin1").strip()
        size = int(h[48:58].decode().strip() or 0)
        body = off + 60
        if name.startswith("#1/"):
            n = int(name[3:]); name = data[body:body + n].rstrip(b"\0").decode("latin1")
        names.append(name)
        off = body + size + (size & 1)
    idx = [n for n in names if n.startswith("__.SYMDEF") or n in ("/", "//", "/SYM64/")]
    return f"{tag}: archive, {len(names)} members, index {idx or 'NONE'}, first {names[:4]}"

for p in sys.argv[1:]:
    d = open(p, "rb").read()
    if d[:4] == b"\xca\xfe\xba\xbe":
        n = struct.unpack(">I", d[4:8])[0]
        for i in range(n):
            cpu, _, off, size, _ = struct.unpack(">IIIII", d[8 + 20 * i:28 + 20 * i])
            print(ar(d[off:off + size], f"{p} [{CPU.get(cpu, hex(cpu))}]"))
    else:
        print(ar(d, p))
