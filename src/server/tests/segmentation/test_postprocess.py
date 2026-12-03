import numpy as np
import pytest
import SimpleITK as sitk

from holo.segmentation import labels
from holo.segmentation.postprocess import remove_stray_pieces

LIVER, SPLEEN, AORTA = labels.id_of("liver"), labels.id_of("spleen"), labels.id_of("aorta")


def clean(array: np.ndarray) -> np.ndarray:
    return sitk.GetArrayFromImage(remove_stray_pieces(sitk.GetImageFromArray(array)))


def map_with(label_id: int, small_voxels: int) -> np.ndarray:
    """A 1000-voxel piece and, apart from it, a piece of `small_voxels` (10 × 10 × n)."""
    array = np.zeros((30, 12, 12), np.uint16)
    array[0:10, 0:10, 0:10] = label_id
    array[20 : 20 + small_voxels // 100, 0:10, 0:10] = label_id
    return array


@pytest.mark.parametrize(("small_voxels", "kept"), [(100, False), (200, True), (300, True)])  # 10%, exactly 20%, 30%
def test_pieces_under_a_fifth_of_the_largest_are_removed(small_voxels, kept):
    array = map_with(LIVER, small_voxels)
    expected = array.copy() if kept else map_with(LIVER, 0)
    np.testing.assert_array_equal(clean(array), expected)


def test_pieces_touching_at_a_corner_are_one_piece():
    array = np.zeros((20, 20, 20), np.uint16)
    array[0:10, 0:10, 0:10] = LIVER
    array[10:12, 10:12, 10:12] = LIVER  # 8 voxels, diagonal neighbour of the big piece's corner
    np.testing.assert_array_equal(clean(array), array)


def test_organs_not_in_the_list_are_untouched():
    array = map_with(AORTA, 100)
    np.testing.assert_array_equal(clean(array), array)


def test_only_the_organs_stray_voxels_change():
    array = map_with(LIVER, 100)
    array[12:15, 0:10, 0:10] = SPLEEN  # inside the liver's box, between its pieces
    array[1:3, 1:3, 1:3] = AORTA  # another label inside the liver itself
    expected = array.copy()
    expected[20] = 0  # the liver's 100-voxel stray piece
    np.testing.assert_array_equal(clean(array), expected)


def test_several_organs_cleaned_in_one_pass():
    array = np.concatenate([map_with(LIVER, 100), map_with(SPLEEN, 100)])
    expected = np.concatenate([map_with(LIVER, 0), map_with(SPLEEN, 0)])
    np.testing.assert_array_equal(clean(array), expected)


def test_no_organs():
    array = np.zeros((4, 4, 4), np.uint16)
    np.testing.assert_array_equal(clean(array), array)


def test_geometry_and_type_kept():
    image = sitk.GetImageFromArray(map_with(LIVER, 100))
    image.SetSpacing((0.7, 0.8, 2.5))
    image.SetOrigin((-100.0, 20.0, 35.5))
    image.SetDirection((0.0, 1.0, 0.0, -1.0, 0.0, 0.0, 0.0, 0.0, 1.0))
    out = remove_stray_pieces(image)
    assert (out.GetSize(), out.GetSpacing(), out.GetOrigin(), out.GetDirection()) == (
        image.GetSize(), image.GetSpacing(), image.GetOrigin(), image.GetDirection()
    )  # fmt: skip
    assert out.GetPixelID() == sitk.sitkUInt16
    assert sitk.GetArrayViewFromImage(image)[20].any()  # the input is not modified
