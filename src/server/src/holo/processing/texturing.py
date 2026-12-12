"""Per-vertex colouring for the two mesh styles.

The coloured style is one flat colour per tissue. The textured style draws each tissue's own texture (a procedural
material baked in Blender, see tools/make_textures.py), but MZ3 and NiiVue have no UVs or image textures and vertices
sit about 1 mm apart, too coarse to carry that detail. So its vertices only say what to draw: red is how much ambient
light reaches the vertex (occlusion by surrounding tissue, see occlusion.py, and its own creases), green the tissue's
index in Tissue order (= the viewer's texture-array layer). The viewer's shader then draws that tissue's texture per
pixel, projected along the three axes in mm so no UVs are needed (and is told which style it is drawing).
"""

from dataclasses import dataclass
from enum import StrEnum

import numpy as np
import numpy.typing as npt
import trimesh
from scipy import sparse

from holo.segmentation import labels

# One RGBA row per vertex, uint8 0-255, as MZ3 stores it.
VertexColours = npt.NDArray[np.uint8]
RGB = tuple[int, int, int]


class Tissue(StrEnum):
    """Tissue kinds that share a look; many labels map to one. Order = the viewer's texture layers (append only)."""

    liver = "liver"
    spleen = "spleen"
    kidney = "kidney"
    pancreas = "pancreas"
    adrenal = "adrenal"
    thyroid = "thyroid"
    prostate = "prostate"
    gallbladder = "gallbladder"
    heart = "heart"
    muscle = "muscle"
    bone = "bone"
    lung = "lung"
    gut = "gut"
    bladder = "bladder"
    artery = "artery"
    vein = "vein"
    nerve = "nerve"
    brain = "brain"
    other = "other"


@dataclass(frozen=True)
class TissueLook:
    """How a tissue appears in each mesh style."""

    colour: RGB
    """Flat colour for the coloured style."""
    tile_mm: float
    """Textured: how much surface one repeat of the texture covers."""
    relief: float = 0.6
    """Textured: strength of the texture's normal map, 0 flat."""
    gloss: float = 0.6
    """Textured: strength of the wet highlight, 0-1 (scaled per pixel by the texture's wetness)."""
    translucency: float = 0.5
    """Textured: how far light scatters under the surface, 0-1: softer shading with a red terminator."""


TISSUES: dict[Tissue, TissueLook] = {
    Tissue.liver: TissueLook((150, 60, 50), 90, 0.35, 0.9, 0.45),
    Tissue.spleen: TissueLook((130, 50, 70), 70, 0.4, 0.7, 0.5),
    Tissue.kidney: TissueLook((170, 80, 70), 60, 0.4, 0.75, 0.5),
    Tissue.pancreas: TissueLook((225, 185, 140), 45, 0.9, 0.4, 0.6),
    Tissue.adrenal: TissueLook((215, 170, 80), 30, 0.7, 0.4, 0.5),
    Tissue.thyroid: TissueLook((160, 80, 65), 40, 0.5, 0.6, 0.55),
    Tissue.prostate: TissueLook((205, 160, 140), 40, 0.4, 0.5, 0.6),
    Tissue.gallbladder: TissueLook((95, 125, 65), 50, 0.3, 1.0, 0.8),
    Tissue.heart: TissueLook((140, 50, 45), 80, 0.6, 0.8, 0.45),
    Tissue.muscle: TissueLook((180, 70, 70), 55, 1.4, 0.55, 0.5),
    Tissue.bone: TissueLook((230, 220, 195), 45, 0.6, 0.25, 0.3),
    Tissue.lung: TissueLook((225, 150, 160), 110, 0.5, 0.8, 0.75),
    Tissue.gut: TissueLook((210, 150, 130), 70, 0.5, 0.9, 0.75),
    Tissue.bladder: TissueLook((225, 195, 185), 80, 0.3, 0.8, 0.8),
    Tissue.artery: TissueLook((185, 60, 58), 45, 0.3, 0.8, 0.6),
    Tissue.vein: TissueLook((80, 72, 135), 45, 0.3, 0.8, 0.7),
    Tissue.nerve: TissueLook((235, 220, 175), 40, 0.4, 0.5, 0.5),
    Tissue.brain: TissueLook((215, 180, 175), 70, 0.5, 0.8, 0.7),
    Tissue.other: TissueLook((200, 170, 150), 60, 0.4, 0.6, 0.6),
}
"""Starting values; tune by eye in the viewer."""

# "cartilage": the costal cartilages join the ribs to the sternum, so they read as part of the rib cage
BONES = (
    "bone", "vertebrae", "rib", "humerus", "scapula", "clavicula", "femur", "hip", "sacrum", "skull", "sternum",
    "cartilage", "hyoid", "zygomatic", "styloid", "hard palate",
)  # fmt: skip
# Name words → tissue, checked in order: findings first (a liver tumour isn't liver), then vessels (the portal and
# splenic vein isn't spleen), gallbladder before bladder, then organs. Names come from segmentation/labels.json.
KEYWORDS: list[tuple[tuple[str, ...], Tissue]] = [
    (("tumor", "cyst", "mass", "lesion", "cancer"), Tissue.other),
    (("artery", "arteries", "aorta", "trunk"), Tissue.artery),
    (("vein", "vena", "venous", "vessel"), Tissue.vein),
    (("liver", "hepatic"), Tissue.liver),
    (("kidney",), Tissue.kidney),
    (("spleen",), Tissue.spleen),
    (BONES, Tissue.bone),
    (("heart", "atrium", "left ventricle", "right ventricle", "myocardium"), Tissue.heart),
    (("gluteus", "autochthon", "iliopsoas", "soft palate"), Tissue.muscle),
    (("lung",), Tissue.lung),
    (("gallbladder",), Tissue.gallbladder),
    (("bladder",), Tissue.bladder),
    (("stomach", "duodenum", "bowel", "colon", "esophagus", "rectum"), Tissue.gut),
    (("pancreas",), Tissue.pancreas),
    (("adrenal",), Tissue.adrenal),
    (("thyroid", "gland"), Tissue.thyroid),  # the salivary glands too: glandular, as the thyroid
    (("prostate",), Tissue.prostate),
    (
        (
            "brain",
            "cerebellum",
            "caudate",
            "lentiform",
            "insular",
            "internal capsule",
            "sulcus",
            "frontal lobe",
            "parietal lobe",
            "occipital lobe",
            "temporal lobe",
            "thalamus",
            "subarachnoid",
            "septum pellucidum",
        ),
        Tissue.brain,
    ),
    (("spinal cord", "nerve"), Tissue.nerve),
]


def tissue_of(name: str) -> Tissue:
    """The tissue a label name belongs to; `Tissue.other` when no word matches."""
    words = name.lower()
    return next((tissue for keys, tissue in KEYWORDS if any(key in words for key in keys)), Tissue.other)


# Label id → tissue. Every model uses the shared label ids, so one map serves all. Labels missing here are `other`.
LABELS: dict[int, Tissue] = {
    i: tissue for i, label in labels.BY_ID.items() if (tissue := tissue_of(label.name)) is not Tissue.other
}
TISSUE_INDEX = {tissue: i for i, tissue in enumerate(Tissue)}


def colour_flat(mesh: trimesh.Trimesh, colour: RGB) -> VertexColours:
    """Give every vertex of `mesh` the same colour."""
    return np.tile(np.array([*colour, 255], dtype=np.uint8), (len(mesh.vertices), 1))


CREASE_DARKENING = 0.3  # how dark the deepest creases get, 0-1
CREASE_RINGS = 4  # neighbour rings the crease measure is averaged over: wider creases, less speckle


def textured(mesh: trimesh.Trimesh, tissue: Tissue, ambient: npt.NDArray[np.float64] | None = None) -> VertexColours:
    """Per-vertex data of `mesh` for the textured style: R light (`ambient`, 0-1 per vertex, and darker in creases),
    G the tissue's index."""
    light = 1.0 - CREASE_DARKENING * creases(mesh)
    if ambient is not None:
        light *= ambient
    rgba = np.zeros((len(mesh.vertices), 4), np.uint8)
    rgba[:, 0] = np.clip(np.rint(255 * light), 0, 255)
    rgba[:, 1] = TISSUE_INDEX[tissue]
    rgba[:, 3] = 255
    return rgba


def creases(mesh: trimesh.Trimesh) -> npt.NDArray[np.float64]:
    """Per vertex, 0 on flat or bulging surface up to 1 in tight folds (a cheap stand-in for ambient occlusion)."""
    vertices = np.asarray(mesh.vertices, dtype=np.float64)
    edges = np.asarray(mesh.edges_unique)
    n = len(vertices)
    if not len(edges):
        return np.zeros(n)
    ones = np.ones(len(edges))
    adjacency = sparse.coo_matrix((ones, (edges[:, 0], edges[:, 1])), shape=(n, n)).tocsr()
    adjacency = adjacency + adjacency.T
    degree = np.maximum(np.asarray(adjacency.sum(axis=1)).ravel(), 1.0)
    average = sparse.diags(1.0 / degree) @ adjacency  # row-normalised: neighbour mean
    # How far the neighbours' centre sits outside the surface (along the normal), per mm of edge: > 0 in a fold
    edge_mm = float(np.linalg.norm(vertices[edges[:, 0]] - vertices[edges[:, 1]], axis=1).mean())
    concave = np.einsum("ij,ij->i", average @ vertices - vertices, np.asarray(mesh.vertex_normals)) / edge_mm
    for _ in range(CREASE_RINGS):
        concave = average @ concave
    return np.clip(concave * 8.0, 0.0, 1.0)
