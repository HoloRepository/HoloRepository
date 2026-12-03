"""Clean-up of the final label map: stray pieces removed from organs that should be one piece (the prototype's rule)."""

from typing import cast

import numpy as np
import SimpleITK as sitk
from scipy import ndimage

from holo.segmentation import labels

# Organs that are one piece; tubes (aorta, venae cavae, esophagus, trachea, spinal cord) and everything else are left
# alone. Resolved at import, so a wrong name fails at startup.
SINGLE_PIECE_ORGANS = (
    "liver", "spleen", "pancreas", "gallbladder", "stomach", "left kidney", "right kidney", "left adrenal gland",
    "right adrenal gland", "bladder", "heart", "brain", "thyroid gland", "sternum", "sacrum", "prostate",
)  # fmt: skip
SINGLE_PIECE_IDS = frozenset(labels.id_of(name) for name in SINGLE_PIECE_ORGANS)
STRAY_FRACTION = 0.2  # pieces smaller than this fraction of the organ's largest piece are dropped
CONNECTIVITY = np.ones((3, 3, 3), bool)  # 26-connected: thin organs touch diagonally


def remove_stray_pieces(label_map: sitk.Image) -> sitk.Image:
    """The label map with stray pieces of single-piece organs set to background; same geometry."""
    array = sitk.GetArrayFromImage(label_map)  # a copy, edited in place below
    for index, box in enumerate(ndimage.find_objects(array)):
        label_id = index + 1
        if box is None or label_id not in SINGLE_PIECE_IDS:
            continue
        region = array[box]  # a view: edits land in `array`
        pieces, count = cast(tuple[np.ndarray, int], ndimage.label(region == label_id, structure=CONNECTIVITY))
        if count <= 1:
            continue
        sizes = np.bincount(pieces.ravel())
        sizes[0] = 0  # background
        stray = sizes < STRAY_FRACTION * sizes.max()
        stray[0] = False
        region[stray[pieces]] = 0
    cleaned = sitk.GetImageFromArray(array)
    cleaned.CopyInformation(label_map)
    return cleaned
