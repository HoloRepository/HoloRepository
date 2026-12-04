import json

import numpy as np
import pytest
import SimpleITK as sitk

from holo.segmentation import labels, postprocess
from holo.segmentation.postprocess import remove_out_of_place_pieces, remove_stray_pieces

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


# ---------------------------------------------------------------- height check

SKULL = labels.id_of("skull")
# 10 mm voxels, numpy z upwards: T10 (level 16) at z = 10 … L1 (level 19) at z = 7, so level = 26 - z
VERTEBRAE = {labels.id_of(f"vertebrae {v}"): z for v, z in (("T10", 10), ("T11", 9), ("T12", 8), ("L1", 7))}


def spine_map() -> np.ndarray:
    array = np.zeros((20, 3, 3), np.uint16)
    for vertebra, z in VERTEBRAE.items():
        array[z, 1, 1] = vertebra  # one 10 mm voxel: 1 mL, over the 0.7 mL minimum
    return array


def check(array: np.ndarray, flip: bool = False, spacing: float = 10.0) -> np.ndarray:
    image = sitk.GetImageFromArray(array)
    image.SetSpacing((spacing,) * 3)
    if flip:  # numpy z runs downwards: same anatomy stored the other way up
        image.SetDirection((1, 0, 0, 0, 1, 0, 0, 0, -1))
    return sitk.GetArrayFromImage(remove_out_of_place_pieces(image))


@pytest.fixture(autouse=True)
def heights(monkeypatch):
    """A fixed table: the tests don't depend on the learned one."""
    monkeypatch.setattr(postprocess, "HEIGHTS", {LIVER: (18.0, 20.0), SKULL: (-10.0, 0.0)})


@pytest.mark.parametrize(("z", "kept"), [(10, True), (11, False), (4, True), (3, False)])  # levels 16, 15, 22, 23
def test_pieces_more_than_the_margin_outside_their_range_are_removed(z, kept):
    array = spine_map()
    array[z, 0, 0] = LIVER  # liver: levels 18-20, margin 2 → kept within levels 16-22
    expected = array.copy()
    if not kept:
        expected[z, 0, 0] = 0
    np.testing.assert_array_equal(check(array), expected)


def test_a_piece_reaching_into_its_range_is_kept():
    array = spine_map()
    array[0:8, 0, 0] = LIVER  # levels 19-26: only partly outside
    np.testing.assert_array_equal(check(array), array)


def test_only_the_out_of_place_piece_of_a_structure_is_removed():
    array = spine_map()
    array[6, 0, 0] = SKULL  # level 20: skull belongs above level 2
    array[7, 0, 0] = LIVER
    expected = array.copy()
    expected[6, 0, 0] = 0
    np.testing.assert_array_equal(check(array), expected)


def test_same_result_stored_upside_down():
    array = spine_map()
    array[6, 0, 0] = SKULL
    np.testing.assert_array_equal(check(array[::-1].copy(), flip=True), check(array)[::-1])


def test_structures_not_in_the_table_are_untouched():
    array = spine_map()
    array[0, 0, 0] = AORTA
    np.testing.assert_array_equal(check(array), array)


def test_no_change_with_fewer_than_three_vertebrae():
    array = spine_map()
    array[array == labels.id_of("vertebrae L1")] = 0
    array[array == labels.id_of("vertebrae T12")] = 0
    array[6, 0, 0] = SKULL
    np.testing.assert_array_equal(check(array), array)


def test_vertebra_fragments_dont_count():
    array = spine_map()
    array[6, 0, 0] = SKULL
    np.testing.assert_array_equal(check(array, spacing=5.0), array)  # 5 mm voxels: each vertebra 0.125 mL


def test_no_change_when_the_vertebrae_are_out_of_order():
    array = spine_map()
    t10, l1 = labels.id_of("vertebrae T10"), labels.id_of("vertebrae L1")
    array[10, 1, 1], array[7, 1, 1] = l1, t10
    array[6, 0, 0] = SKULL
    np.testing.assert_array_equal(check(array), array)


def test_the_learned_table_names_match_the_labels(tmp_path, monkeypatch):
    assert len(postprocess._load_heights()) > 100
    bad = tmp_path / "heights.json"
    bad.write_text(json.dumps({str(LIVER): {"name": "spleen", "levels": [0, 1]}}))
    monkeypatch.setattr(postprocess, "HEIGHTS_FILE", bad)
    with pytest.raises(ValueError, match="not 'spleen'"):
        postprocess._load_heights()
