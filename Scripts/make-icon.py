"""The app icon: the extension's tiny timing tower (scripts/make-icons.py in f1-pitwall),
inset to the macOS icon grid. Run from the repo root: python3 Scripts/make-icon.py"""

import struct, sys, zlib
from pathlib import Path

def png(size: int) -> bytes:
    ss = 4  # supersampling
    n = size * ss
    bars = [(0.22, 0.30, 0.78, (225, 6, 0)), (0.45, 0.30, 0.64, (240, 240, 240)), (0.68, 0.30, 0.52, (240, 240, 240))]
    rows = []
    for py in range(size):
        row = bytearray([0])
        for px in range(size):
            acc = [0, 0, 0, 0]
            for sy in range(ss):
                for sx in range(ss):
                    x = ((px * ss + sx + 0.5) / n - 0.1) / 0.8
                    y = ((py * ss + sy + 0.5) / n - 0.1) / 0.8
                    r = 0.2  # corner radius
                    cx = min(max(x, r), 1 - r); cy = min(max(y, r), 1 - r)
                    if not (0 <= x <= 1 and 0 <= y <= 1) or (x - cx) ** 2 + (y - cy) ** 2 > r * r:
                        continue
                    col = (14, 14, 18)
                    for top, left, right, c in bars:
                        if top <= y <= top + 0.13 and left <= x <= right:
                            col = c
                    acc[0] += col[0]; acc[1] += col[1]; acc[2] += col[2]; acc[3] += 255
            k = ss * ss
            row += bytes([acc[0] // k, acc[1] // k, acc[2] // k, acc[3] // k]) if acc[3] else bytes(4)
        rows.append(bytes(row))
    raw = b"".join(rows)
    chunk = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")


if __name__ == "__main__":
    import json
    dest = Path("PitWall/Resources/Assets.xcassets/AppIcon.appiconset")
    dest.mkdir(parents=True, exist_ok=True)
    images = []
    for pt in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            px = pt * scale
            name = f"icon_{pt}x{pt}{'@2x' if scale == 2 else ''}.png"
            (dest / name).write_bytes(png(px))
            images.append({"idiom": "mac", "size": f"{pt}x{pt}", "scale": f"{scale}x", "filename": name})
    (dest / "Contents.json").write_text(json.dumps({"images": images, "info": {"author": "xcode", "version": 1}}, indent=2))
