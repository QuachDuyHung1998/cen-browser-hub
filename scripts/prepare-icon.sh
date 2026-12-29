#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
out_dir="${1:-$PWD/.build/icon}"
mkdir -p "$out_dir"
if [ -f "$out_dir/AppIcon.icns" ]; then
    exit 0
fi

work=$(mktemp -d "$out_dir/iconbuild.XXXXXX")
trap 'rm -rf "$work"' EXIT

/usr/bin/python3 - "$work/master.png" <<'PY'
import math, struct, sys, zlib

W = H = 512
buf = bytearray(W * H * 4)

def clamp(v, lo=0.0, hi=1.0):
    return lo if v < lo else (hi if v > hi else v)

def smoothstep(e0, e1, x):
    t = clamp((x - e0) / (e1 - e0))
    return t * t * (3.0 - 2.0 * t)

cx = cy = (W - 1) * 0.5
half = 212.0

for y in range(H):
    ny = (y - cy) / half
    ay = abs(ny)
    row_off = y * W * 4
    for x in range(W):
        nx = (x - cx) / half
        ax = abs(nx)
        d_sq = (ax ** 4.6 + ay ** 4.6) ** (1.0 / 4.6)
        alpha = 1.0 - smoothstep(0.988, 1.005, d_sq)
        if alpha <= 0.0:
            continue

        t = clamp((nx + ny + 1.6) / 3.2)
        r = 6.0 * (1.0 - t) + 18.0 * t
        g = 68.0 * (1.0 - t) + 168.0 * t
        b = 70.0 * (1.0 - t) + 152.0 * t

        glow = clamp(1.0 - math.hypot(nx + 0.25, ny + 0.45) * 0.95)
        r += 24.0 * glow * glow
        g += 52.0 * glow * glow
        b += 46.0 * glow * glow

        rim = smoothstep(0.94, 0.985, d_sq) * (1.0 - smoothstep(0.985, 1.002, d_sq))
        r += 70.0 * rim
        g += 110.0 * rim
        b += 105.0 * rim

        sy = ny + 0.03
        sx = ax
        shield_top = -0.52
        shield_bot = 0.56
        in_shield = 0.0
        if shield_top <= sy <= shield_bot:
            prog = (sy - shield_top) / (shield_bot - shield_top)
            max_w = 0.46 * (1.0 - 0.12 * prog if prog < 0.48 else max(0.0, 1.0 - ((prog - 0.48) / 0.52) ** 1.45))
            in_shield = 1.0 - smoothstep(max_w - 0.02, max_w + 0.012, sx)

        if in_shield > 0.0:
            sr, sg, sb = 242.0, 252.0, 250.0
            dist_c = math.hypot(nx, ny + 0.01)
            ring = 1.0 - smoothstep(0.022, 0.036, abs(dist_c - 0.22))
            horiz = 1.0 - smoothstep(0.018, 0.032, abs(ny + 0.01)) if dist_c < 0.225 else 0.0
            vert = 1.0 - smoothstep(0.018, 0.032, abs(nx)) if dist_c < 0.225 else 0.0
            meridian = 1.0 - smoothstep(0.018, 0.032, abs((nx * 1.65) ** 2 + ((ny + 0.01) / 0.22) ** 2 - 1.0) * 0.12) if dist_c < 0.22 else 0.0
            cut = clamp(max(ring, horiz, vert, meridian))
            if dist_c < 0.215:
                fill_core = 1.0 - smoothstep(0.195, 0.212, dist_c)
                sr = sr * (1.0 - fill_core * 0.88) + 10.0 * (fill_core * 0.88)
                sg = sg * (1.0 - fill_core * 0.88) + 132.0 * (fill_core * 0.88)
                sb = sb * (1.0 - fill_core * 0.88) + 122.0 * (fill_core * 0.88)
            if cut > 0.0:
                sr = sr * (1.0 - cut) + 245.0 * cut
                sg = sg * (1.0 - cut) + 255.0 * cut
                sb = sb * (1.0 - cut) + 253.0 * cut

            r = r * (1.0 - in_shield * 0.96) + sr * (in_shield * 0.96)
            g = g * (1.0 - in_shield * 0.96) + sg * (in_shield * 0.96)
            b = b * (1.0 - in_shield * 0.96) + sb * (in_shield * 0.96)

        i = row_off + x * 4
        buf[i] = int(clamp(r / 255.0) * 255)
        buf[i + 1] = int(clamp(g / 255.0) * 255)
        buf[i + 2] = int(clamp(b / 255.0) * 255)
        buf[i + 3] = int(alpha * 255)

raw = bytearray()
stride = W * 4
for y in range(H):
    raw.append(0)
    raw.extend(buf[y * stride:(y + 1) * stride])

def chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

png = bytearray(b"\x89PNG\r\n\x1a\n")
png.extend(chunk(b"IHDR", struct.pack(">IIBBBBB", W, H, 8, 6, 0, 0, 0)))
png.extend(chunk(b"IDAT", zlib.compress(bytes(raw), 6)))
png.extend(chunk(b"IEND", b""))
with open(sys.argv[1], "wb") as f:
    f.write(png)
PY

sips -z 1024 1024 "$work/master.png" --out "$work/1024.png" >/dev/null
cp "$work/master.png" "$work/512.png"
for sz in 256 128 64 32 16; do
    sips -z "$sz" "$sz" "$work/master.png" --out "$work/${sz}.png" >/dev/null
done

/usr/bin/python3 - "$work" "$out_dir/AppIcon.icns" <<'PY'
import pathlib, struct, sys

work = pathlib.Path(sys.argv[1])
entries = [
    (b"icp4", "16.png"),
    (b"icp5", "32.png"),
    (b"ic11", "32.png"),
    (b"ic12", "64.png"),
    (b"ic07", "128.png"),
    (b"ic13", "256.png"),
    (b"ic08", "256.png"),
    (b"ic14", "512.png"),
    (b"ic09", "512.png"),
    (b"ic10", "1024.png"),
]
chunks = bytearray()
for tag, name in entries:
    data = (work / name).read_bytes()
    chunks.extend(tag)
    chunks.extend(struct.pack(">I", 8 + len(data)))
    chunks.extend(data)

icns = b"icns" + struct.pack(">I", 8 + len(chunks)) + bytes(chunks)
pathlib.Path(sys.argv[2]).write_bytes(icns)
PY
