"""Write src/holo/viewer_textures/<tissue>.jpg and <tissue>_normal.jpg, one pair per Tissue (not shipped).

Run from src/server: uv run python tools/make_textures.py SOURCES_DIR

SOURCES_DIR holds the source images named in SOURCES below: seamless tiles prepared from openly licensed photos of real
specimens (cropped, de-lit and seam-blended), and seamless CC0 material scans where no good specimen photo exists. Each
tissue gets a SIZE x SIZE tileable colour map, nudged towards the tissue's colour (fully for the material scans, which
only lend their structure, lightly for the specimen photos), and an OpenGL normal map: the source's own when it has
one, else derived from the colour map's fine brightness detail. The heart mixes epicardial fat with vessels into its
myocardium in soft patches. CREDITS.md lists every source with its licence; CC BY-SA sources keep their licence.
"""

import sys
from dataclasses import dataclass
from pathlib import Path

import numpy as np
from PIL import Image
from scipy import ndimage

from holo.processing.texturing import TISSUES, Tissue

OUT = Path(__file__).parents[1] / "src" / "holo" / "viewer_textures"
SIZE = 512
EDITS = "cropped, de-lit, seam-blended, colour-graded and resized"


@dataclass(frozen=True)
class Source:
    colour: str
    """Colour map, relative to SOURCES_DIR."""
    recolour: float
    """0-1: how far its average colour is moved to the tissue's (1 for material scans that only lend structure)."""
    credit: str
    """Markdown: title, author, licence and link."""
    contrast: float = 1.0
    """Scales the colour variation around its average: < 1 to calm a busy source."""
    normal: str | None = None
    """OpenGL normal map, when the source has one."""
    patches: str | None = None
    """A second colour map mixed in soft patches (the heart's fat and vessels)."""
    patches_credit: str | None = None


AMBIENTCG = "[ambientCG](https://ambientcg.com), CC0"
SOURCES: dict[Tissue, Source] = {
    Tissue.liver: Source(
        "textures2/liver/prepared/pig-capsule_albedo.png", 0.3,
        "[Domuz ciğeri](https://commons.wikimedia.org/wiki/File:Domuz_ci%C4%9Feri.jpg) by Joris Egger, CC BY-SA 4.0",
    ),
    Tissue.spleen: Source(
        "textures2/spleen/prepared/laparoscopic_capsule_albedo.png", 0.9,
        "[Spleen](https://commons.wikimedia.org/wiki/File:Spleen.jpg) by Hic et nunc, CC BY-SA 3.0",
    ),
    Tissue.kidney: Source(
        "textures2/kidney/prepared/lamb_smooth_capsule_albedo.png", 0.2,
        "[Kidney of lamb 3](https://commons.wikimedia.org/wiki/File:Kidney_of_lamb_3.jpg) by Jurfeld, CC BY 4.0",
    ),
    Tissue.pancreas: Source(
        "textures2/glands/prepared/pancreas_cauliflower_lobules_albedo.png", 0.8,
        "[Cauliflower-closeup-view5](https://commons.wikimedia.org/w/index.php?curid=18459540) by Navaneeth Krishnan S"
        " (Edukeralam), CC BY-SA 3.0",
    ),
    Tissue.adrenal: Source(
        "textures2/glands/prepared/adrenal_orange_folds_albedo.png", 0.6,
        "[orange](https://www.flickr.com/photos/57201140@N08/8735341475) by Gwyrosydd, CC BY 2.0",
    ),
    Tissue.thyroid: Source(
        "textures2/glands/prepared/thyroid_uthman_gross_albedo.png", 0.3,
        "[Diffuse Thyroid Hyperplasia](https://www.flickr.com/photos/78147607@N00/3334227546) by Ed Uthman, CC BY 2.0",
    ),
    Tissue.prostate: Source(
        "textures2/glands/prepared/prostate_benign_specimen_albedo.png", 0.3,
        "[Benign Hypertrophy of Prostate](https://commons.wikimedia.org/wiki/File:Benign_Hypertrophy_of_Prostate.jpg)"
        " by Netha Hussain, CC BY-SA 3.0",
    ),
    Tissue.gallbladder: Source(
        "textures2/gallbladder/prepared/serosa_dark_olive_albedo.png", 0.2,
        "[Macro Vésicule biliaire - Cholécystite 55-o.apatho-1522d-vesbil](https://commons.wikimedia.org/wiki/"
        "File:Macro_V%C3%A9sicule_biliaire_-_Chol%C3%A9cystite_55-o.apatho-1522d-vesbil.jpg) by Denis Desaulniers /"
        " Bernard Têtu, CC BY-SA 4.0",
    ),
    Tissue.heart: Source(
        "textures2/heart/prepared/pig-dark-epicardium_albedo.png", 0.1,
        "[Observación macroscópica ... corazón de cerdo. Histolabet 02](https://commons.wikimedia.org/wiki/"
        "File:Observaci%C3%B3n_macrosc%C3%B3pica_y_disecci%C3%B3n_de_cavidades_y_arterias_coronarias_en_coraz%C3%B3n"
        "_de_cerdo._Histolabet_02.jpg) by Histolabet, CC BY-SA 4.0",
        patches="textures2/heart/prepared/human-fat-vessels_albedo.png",
        patches_credit="[Human heart male adult autopsy](https://commons.wikimedia.org/wiki/"
        "File:Human_heart_male_adult_autopsy.jpg) by Jebulon, CC0",
    ),
    Tissue.muscle: Source(
        "textures2/skeletal_muscle/prepared/flank_fascicles_albedo.png", 0.85,
        "[Flank steaks](https://commons.wikimedia.org/wiki/File:Flank_steaks.jpg) by Pannet, CC BY-SA 4.0",
    ),
    Tissue.bone: Source(
        "textures/bone_cartilage/Plaster001/Plaster001_1K-JPG_Color.jpg", 1.0, f"Plaster001, {AMBIENTCG}",
        normal="textures/bone_cartilage/Plaster001/Plaster001_1K-JPG_NormalGL.jpg",
    ),
    Tissue.lung: Source(
        "textures/lungs/mud_cracked_dry_riverbed_002/mud_cracked_dry_riverbed_002_diff_1k.png", 1.0,
        "[Mud Cracked Dry Riverbed 002](https://polyhaven.com/a/mud_cracked_dry_riverbed_002), Poly Haven, CC0",
        normal="textures/lungs/mud_cracked_dry_riverbed_002/mud_cracked_dry_riverbed_002_nor_gl_1k.png",
    ),
    Tissue.gut: Source(
        "textures/gut_bladder/marble021/Marble021_1K-JPG_Color.jpg", 1.0, contrast=1.6, credit=
        f"Marble021, {AMBIENTCG}",
    ),
    Tissue.bladder: Source(
        "textures/gut_bladder/marble021/Marble021_1K-JPG_Color.jpg", 1.0, f"Marble021, {AMBIENTCG}",
    ),
    Tissue.artery: Source(
        "textures/vessels_nerves/Clay007/Clay007_1K-JPG_Color.jpg", 1.0, f"Clay007, {AMBIENTCG}",
    ),
    Tissue.vein: Source(
        "textures/vessels_nerves/Clay009/Clay009_1K-JPG_Color.jpg", 1.0, f"Clay009, {AMBIENTCG}",
    ),
    Tissue.nerve: Source(
        "textures/vessels_nerves/Clay007/Clay007_1K-JPG_Color.jpg", 1.0, f"Clay007, {AMBIENTCG}",
    ),
    Tissue.brain: Source(
        "textures/vessels_nerves/Clay009/Clay009_1K-JPG_Color.jpg", 1.0, f"Clay009, {AMBIENTCG}",
    ),
    Tissue.other: Source(
        "textures/vessels_nerves/Clay009/Clay009_1K-JPG_Color.jpg", 1.0, f"Clay009, {AMBIENTCG}",
    ),
}  # fmt: skip


def load(path: Path) -> np.ndarray:
    """An image as SIZE x SIZE x 3 floats 0-1."""
    image = Image.open(path).convert("RGB").resize((SIZE, SIZE), Image.Resampling.LANCZOS)
    return np.asarray(image, dtype=np.float64) / 255


def soft_patches(seed: int) -> np.ndarray:
    """A tileable 0-1 mask of soft blobs covering about a quarter of the tile."""
    noise = np.random.default_rng(seed).standard_normal((SIZE, SIZE))
    smooth = ndimage.gaussian_filter(noise, SIZE / 20, mode="wrap")
    return np.clip((smooth - np.percentile(smooth, 72)) / (np.percentile(smooth, 95) - np.percentile(smooth, 72)), 0, 1)


def without_glare(colour: np.ndarray) -> np.ndarray:
    """Specimen photos keep small glints and pale specks from the flash: blend the brightest 4% into their surroundings."""
    grey = colour.mean(axis=2)
    glare = np.clip(
        (grey - np.percentile(grey, 96)) / max(np.percentile(grey, 99.7) - np.percentile(grey, 96), 1e-3), 0, 1
    )
    glare = ndimage.gaussian_filter(glare, 1.5, mode="wrap")[..., None]
    around = np.dstack([ndimage.median_filter(colour[..., c], size=9, mode="wrap") for c in range(3)])
    return colour + (around - colour) * np.clip(glare * 1.5, 0, 1)


def recoloured(colour: np.ndarray, target: tuple[int, int, int], strength: float) -> np.ndarray:
    """`colour` with its average moved `strength` of the way to `target`, by an even shift (a gain would tint its pale
    glints and fascia the opposite hue). At 1 only its brightness pattern is kept, times `target`: a material scan's own
    hues (white marbling, say) can't leak."""
    if strength >= 1.0:
        grey = colour.mean(axis=2, keepdims=True)
        return np.clip(np.array(target) / 255 * grey / max(float(grey.mean()), 1e-3), 0, 1)
    mean = colour.reshape(-1, 3).mean(axis=0)
    return np.clip(colour + strength * (np.array(target) / 255 - mean), 0, 1)


def normal_from(colour: np.ndarray) -> np.ndarray:
    """An OpenGL normal map (0-1) from the colour map's fine brightness detail, as a height."""
    grey = colour.mean(axis=2)
    height = grey - ndimage.gaussian_filter(grey, 16, mode="wrap")
    height /= max(height.std(), 1e-6)
    du = ndimage.sobel(height, axis=1, mode="wrap") / 8
    dv = -ndimage.sobel(height, axis=0, mode="wrap") / 8  # image rows run down, the normal map's v runs up
    n = np.dstack([-du, -dv, np.full_like(du, 1.0)])  # steeper than the photo's own faint relief suggests
    n /= np.linalg.norm(n, axis=2, keepdims=True)
    return n * 0.5 + 0.5


def save(rgb: np.ndarray, path: Path) -> None:
    Image.fromarray(np.rint(rgb * 255).astype(np.uint8), "RGB").save(path, quality=90, optimize=True)


def main() -> None:
    sources = Path(sys.argv[1])
    OUT.mkdir(exist_ok=True)
    for old in OUT.glob("*.png"):
        old.unlink()  # the previous format
    credits = []
    for i, tissue in enumerate(Tissue):
        source = SOURCES[tissue]
        colour = load(sources / source.colour)
        if source.recolour < 1.0:  # a specimen photo
            colour = without_glare(colour)
        if source.contrast != 1.0:
            mean = colour.reshape(-1, 3).mean(axis=0)
            colour = mean + (colour - mean) * source.contrast
        if source.patches:  # fat: paler and less orange than the photo, blended in softly
            fat = recoloured(load(sources / source.patches), (215, 185, 120), 0.6)
            colour += (fat - colour) * 0.45 * soft_patches(i)[..., None]
        colour = recoloured(colour, TISSUES[tissue].colour, source.recolour)
        normal = load(sources / source.normal) if source.normal else normal_from(colour)
        save(colour, OUT / f"{tissue}.jpg")
        save(normal, OUT / f"{tissue}_normal.jpg")
        credits.append(
            f"- `{tissue}`: {source.credit}" + (f"; patches: {source.patches_credit}" if source.patches else "")
        )
        print(tissue, source.colour)
    (OUT / "CREDITS.md").write_text(
        "Made by `tools/make_textures.py`, adapted from these openly licensed images (" + EDITS + "). Files made from a"
        " CC BY-SA source are shared under the same licence; CC BY sources require this attribution.\n\n"
        + "\n".join(credits)
        + "\n",
        encoding="utf-8",
    )


if __name__ == "__main__":
    main()
