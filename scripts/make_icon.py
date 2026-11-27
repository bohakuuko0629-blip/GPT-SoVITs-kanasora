"""Generate a clean Fabric-inspired flowing ribbon macOS .icns icon for GPT-SoVITS カナソラ."""
from __future__ import annotations

import math
import subprocess
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter


def make_base_icon(size: int = 1024) -> Image.Image:
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))

    # Clean macOS squircle background in soft luminous ice-white
    margin = int(size * 0.08)
    radius = int(size * 0.22)
    mask = Image.new("L", (size, size), 0)
    ImageDraw.Draw(mask).rounded_rectangle([margin, margin, size - margin, size - margin], radius=radius, fill=255)

    bg = Image.new("RGBA", (size, size), (255, 255, 255, 255))
    px = bg.load()
    for y in range(size):
        t = y / size
        for x in range(size):
            u = x / size
            mix = 0.5 * t + 0.5 * u
            r = int(252 * (1 - mix) + 234 * mix)
            g = int(253 * (1 - mix) + 242 * mix)
            b = int(255 * (1 - mix) + 255 * mix)
            px[x, y] = (r, g, b, 255)

    img.paste(bg, (0, 0), mask)

    # Draw graceful flowing ribbon / wing "S" curves inspired by Fabric
    ribbon = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    rdraw = ImageDraw.Draw(ribbon)
    cx, cy = size // 2, size // 2

    # Soft ambient aura behind emblem
    aura = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    adraw = ImageDraw.Draw(aura)
    adraw.ellipse([cx - int(size * 0.30), cy - int(size * 0.30), cx + int(size * 0.30), cy + int(size * 0.30)], fill=(120, 145, 245, 70))
    aura = aura.filter(ImageFilter.GaussianBlur(radius=size * 0.06))
    img = Image.alpha_composite(img, aura)

    # Flowing multi-strand curves (sky-blue to periwinkle-indigo)
    strands = [
        (-0.08, (64, 132, 248, 245), 0.048),
        (0.00, (108, 120, 232, 235), 0.042),
        (0.08, (148, 138, 224, 210), 0.034),
    ]
    for offset, color, width_ratio in strands:
        pts = []
        steps = 64
        for i in range(steps + 1):
            p = i / steps
            angle = (p - 0.5) * math.pi * 1.45
            x = cx + math.sin(angle) * size * 0.21 + offset * size * 0.65
            y = cy - (p - 0.5) * size * 0.52 - math.cos(angle * 1.1) * size * 0.05
            pts.append((x, y))
        w = int(size * width_ratio)
        rdraw.line(pts, fill=color, width=w, joint="curve")
        # Round caps
        for ex, ey in (pts[0], pts[-1]):
            rdraw.ellipse([ex - w / 2, ey - w / 2, ex + w / 2, ey + w / 2], fill=color)

    # Small crisp sky-blue accent dot (like a musical note / sky star for カナソラ)
    dx, dy = cx + int(size * 0.22), cy - int(size * 0.20)
    dr = int(size * 0.038)
    rdraw.ellipse([dx - dr, dy - dr, dx + dr, dy + dr], fill=(48, 145, 255, 255))

    img = Image.alpha_composite(img, ribbon)

    # Subtle hairline border
    bdraw = ImageDraw.Draw(img)
    bdraw.rounded_rectangle([margin, margin, size - margin, size - margin], radius=radius, outline=(218, 228, 246, 220), width=int(size * 0.008))
    return img


def build_icns(output_icns: Path) -> None:
    iconset = output_icns.with_suffix(".iconset")
    iconset.mkdir(parents=True, exist_ok=True)
    base = make_base_icon(1024)

    sizes = [16, 32, 128, 256, 512]
    for s in sizes:
        base.resize((s, s), Image.Resampling.LANCZOS).save(iconset / f"icon_{s}x{s}.png")
        base.resize((s * 2, s * 2), Image.Resampling.LANCZOS).save(iconset / f"icon_{s}x{s}@2x.png")

    subprocess.run(["iconutil", "-c", "icns", str(iconset), "-o", str(output_icns)], check=True)
    for p in iconset.iterdir():
        p.unlink()
    iconset.rmdir()


if __name__ == "__main__":
    out = Path(sys.argv[1])
    out.parent.mkdir(parents=True, exist_ok=True)
    build_icns(out)
    print("Generated GPT-SoVITS カナソラ icon:", out)
