"""Write src/holo/viewer_textures/<tissue>.jpg, <tissue>_normal.jpg and <tissue>_surface.jpg, one set per Tissue.

Run from src/server (needs Blender 4.2+ on PATH, or its path in $BLENDER):

    uv run python tools/make_textures.py [--sheet PREVIEW.png] [tissue ...]

Each tissue's look is a procedural material in tools/bake_textures.py. Blender bakes it at twice SIZE (colour, height,
wetness); this script averages that down to SIZE (anti-aliasing) and derives the rest, wrapping around the edges so
everything stays seamless:

- `<tissue>.jpg`: sRGB colour.
- `<tissue>_normal.jpg`: OpenGL tangent-space normal map from the height.
- `<tissue>_surface.jpg`: R wetness (scales the tissue's gloss), G cavity (1 open, darker in the texture's own pits and
  grooves), B height.

`--sheet` also writes a contact sheet of every colour map to eyeball them.
"""

import argparse
import os
import subprocess
import tempfile
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw
from scipy import ndimage

from holo.processing.texturing import Tissue

HERE = Path(__file__).parent
OUT = HERE.parent / "src" / "holo" / "viewer_textures"
SIZE = 512
BUMP = 6.0  # height 0-1 → normal map slope, in texels across the map: higher is rougher
CAVITY_SIGMA = 6.0  # texels: the scale of pits and grooves the cavity map finds
CAVITY_GAIN = 2.5


def bake(names: list[str], folder: Path) -> None:
    blender = os.environ.get("BLENDER", "blender")
    script = HERE / "bake_textures.py"
    cmd = [blender, "-b", "--factory-startup", "-P", str(script), "--", str(folder), str(SIZE * 2), *names]
    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL)


def downsample(image: np.ndarray) -> np.ndarray:
    h, w = image.shape[:2]
    return image.reshape(h // 2, 2, w // 2, 2, *image.shape[2:]).mean(axis=(1, 3))


def normal_map(height: np.ndarray) -> np.ndarray:
    """OpenGL convention (green up): +x right, +y up the image."""
    dx = (np.roll(height, -1, axis=1) - np.roll(height, 1, axis=1)) / 2
    dy = (np.roll(height, 1, axis=0) - np.roll(height, -1, axis=0)) / 2  # rows run down, y runs up
    n = np.stack([-dx * BUMP * SIZE / 64, -dy * BUMP * SIZE / 64, np.ones_like(height)], axis=-1)
    return n / np.linalg.norm(n, axis=-1, keepdims=True) * 0.5 + 0.5


def cavity(height: np.ndarray) -> np.ndarray:
    local = height - ndimage.gaussian_filter(height, CAVITY_SIGMA, mode="wrap")
    return np.clip(1.0 + CAVITY_GAIN * np.minimum(local, 0.0), 0.0, 1.0)


def save(array: np.ndarray, path: Path) -> None:
    Image.fromarray(np.clip(np.rint(array * 255), 0, 255).astype(np.uint8)).save(path, quality=92, subsampling=0)


def finish(name: str, baked: Path) -> np.ndarray:
    maps = np.load(baked / f"{name}.npz")
    albedo, height, gloss = (downsample(maps[k].astype(np.float64)) for k in ("albedo", "height", "gloss"))
    save(albedo, OUT / f"{name}.jpg")
    save(normal_map(height), OUT / f"{name}_normal.jpg")
    save(np.stack([gloss, cavity(height), height], axis=-1), OUT / f"{name}_surface.jpg")
    return albedo


def contact_sheet(albedos: dict[str, np.ndarray], path: Path, cell: int = 200) -> None:
    columns = 5
    rows = -(-len(albedos) // columns)
    sheet = Image.new("RGB", (cell * columns, (cell + 16) * rows), "white")
    draw = ImageDraw.Draw(sheet)
    for i, (name, albedo) in enumerate(albedos.items()):
        x, y = (i % columns) * cell, (i // columns) * (cell + 16)
        tile = Image.fromarray(np.rint(albedo * 255).astype(np.uint8)).resize((cell, cell), Image.LANCZOS)
        sheet.paste(tile, (x, y + 16))
        draw.text((x + 4, y + 2), name, fill="black")
    sheet.save(path)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("tissues", nargs="*", help="only these (default: every Tissue)")
    parser.add_argument("--sheet", type=Path, help="also write a contact sheet of the colour maps here")
    args = parser.parse_args()
    names = args.tissues or [str(t) for t in Tissue]
    if unknown := set(names) - set(Tissue.__members__):
        parser.error(f"unknown tissues: {', '.join(sorted(unknown))}")
    with tempfile.TemporaryDirectory() as folder:
        bake(names, Path(folder))
        albedos = {name: finish(name, Path(folder)) for name in names}
    if args.sheet:
        contact_sheet(albedos, args.sheet)
    print(f"Wrote {len(names)} texture sets to {OUT}")


if __name__ == "__main__":
    main()
