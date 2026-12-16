import json
import threading
import time

import numpy as np
import pytest
import SimpleITK as sitk
from scipy import ndimage

from holo.jobs.pipeline import _clean_up
from holo.segmentation import labels, postprocess
from holo.segmentation.postprocess import (
    Pieces,
    SpineScale,
    clean_up,
    missing_organs,
    relabel_lobe_pieces,
    remove_distant_pieces,
    remove_out_of_place_pieces,
    remove_stray_pieces,
    spine_midline,
    spine_scale,
    swap_sides,
    to_level,
)

LIVER, SPLEEN, AORTA = labels.id_of("liver"), labels.id_of("spleen"), labels.id_of("aorta")


def clean(array: np.ndarray) -> np.ndarray:
    array = array.copy()
    remove_stray_pieces(array)
    return array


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


def test_an_organ_is_judged_with_its_parts():
    """What's left of the heart once an add-on wrote its chambers is a shell in pieces, each joined to the chambers: all
    kept. A scrap of heart away from them is still dropped."""
    heart, atrium, ventricle = (labels.id_of(n) for n in ("heart", "left atrium", "left ventricle"))
    array = np.zeros((30, 12, 12), np.uint16)
    array[0:10, 0:10, 0:5] = atrium
    array[0:10, 0:10, 5:10] = ventricle
    array[0:10, 0:10, 10] = heart  # 100 voxels: a fifth of nothing on its own, the shell of a 1100-voxel heart
    array[0:2, 0:10, 11] = heart  # touches the shell: one piece with it
    array[0:10, 10, 0:3] = heart  # 30 voxels, apart from the shell but on the chambers
    array[25, 0:2, 0:2] = heart  # 4 voxels away from them all: stray
    expected = array.copy()
    expected[25, 0:2, 0:2] = 0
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
    out = clean_up(image, None).image
    assert (out.GetSize(), out.GetSpacing(), out.GetOrigin(), out.GetDirection()) == (
        image.GetSize(), image.GetSpacing(), image.GetOrigin(), image.GetDirection()
    )  # fmt: skip
    assert out.GetPixelID() == sitk.sitkUInt16
    assert sitk.GetArrayViewFromImage(image)[20].any()  # the input is not modified


# ---------------------------------------------------------------- height check

SKULL, FEMUR = labels.id_of("skull"), labels.id_of("left femur")
# 10 mm voxels, numpy z upwards: T10 (level 16) at z = 10 … L1 (level 19) at z = 7, so level = 26 - z
VERTEBRAE = {labels.id_of(f"vertebrae {v}"): z for v, z in (("T10", 10), ("T11", 9), ("T12", 8), ("L1", 7))}


def spine_map() -> np.ndarray:
    """The vertebrae, and the liver's main piece in its range (levels 18-20)."""
    array = np.zeros((20, 3, 3), np.uint16)
    for vertebra, z in VERTEBRAE.items():
        array[z, 1, 1] = vertebra  # one 10 mm voxel: 1 mL, over the 0.7 mL minimum
    array[6:9, 2, 2] = LIVER
    return array


def image_of(array: np.ndarray, flip: bool = False, spacing: float = 10.0) -> sitk.Image:
    image = sitk.GetImageFromArray(array)
    image.SetSpacing((spacing,) * 3)
    if flip:  # numpy z runs downwards: same anatomy stored the other way up
        image.SetDirection((1, 0, 0, 0, 1, 0, 0, 0, -1))
    return image


def check(array: np.ndarray, flip: bool = False, second: np.ndarray | None = None) -> np.ndarray:
    image = image_of(array, flip)
    scale = spine_scale(image)
    assert isinstance(scale, SpineScale)
    array = array.copy()
    remove_out_of_place_pieces(array, image, scale, second)
    return array


@pytest.fixture(autouse=True)
def heights(monkeypatch):
    """A fixed table: the tests don't depend on the learned one."""
    monkeypatch.setattr(postprocess, "HEIGHTS", {LIVER: (18.0, 20.0), SKULL: (-10.0, 0.0), FEMUR: (24.0, np.inf)})


@pytest.mark.parametrize(("z", "kept"), [(10, True), (11, False), (4, True), (3, False)])  # levels 16, 15, 22, 23
def test_pieces_more_than_the_margin_outside_their_range_are_removed(z, kept):
    array = spine_map()
    array[z, 0, 0] = LIVER  # margin 2 → kept within levels 16-22
    expected = array.copy()
    if not kept:
        expected[z, 0, 0] = 0
    np.testing.assert_array_equal(check(array), expected)


@pytest.mark.parametrize(("z", "kept"), [(14, True), (15, False)])  # levels 12, 11
def test_the_largest_piece_gets_a_wider_margin(z, kept):
    array = spine_map()
    array[6:9, 2, 2] = 0
    array[z, 0, 0] = LIVER  # the liver's only piece: margin 6 → kept from level 12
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
    array[14, 0, 0] = LIVER  # level 12: within the largest piece's margin, but this is a smaller piece
    expected = array.copy()
    expected[14, 0, 0] = 0
    np.testing.assert_array_equal(check(array), expected)


def test_an_open_bound_never_removes():
    array = spine_map()
    array[0, 0, 0] = FEMUR  # level 26 and far below: the femur's lower end is open
    array[19, 0, 0] = FEMUR  # level 7: above its range
    expected = array.copy()
    expected[19, 0, 0] = 0
    np.testing.assert_array_equal(check(array), expected)


def test_same_result_stored_upside_down():
    array = spine_map()
    array[19, 0, 0] = LIVER
    np.testing.assert_array_equal(check(array[::-1].copy(), flip=True), check(array)[::-1])


def test_structures_not_in_the_table_are_untouched():
    array = spine_map()
    array[0, 0, 0] = AORTA
    np.testing.assert_array_equal(check(array), array)


def test_the_mL_dropped_are_reported():
    array = spine_map()
    array[17:19, 0, 0] = LIVER  # 2 voxels of 1 mL
    scale = spine_scale(image_of(array))
    assert isinstance(scale, SpineScale)
    assert remove_out_of_place_pieces(array, image_of(array), scale) == {"liver": 2.0}


def test_no_scale_with_fewer_than_three_vertebrae():
    array = spine_map()
    array[np.isin(array, [labels.id_of("vertebrae L1"), labels.id_of("vertebrae T12")])] = 0
    assert spine_scale(image_of(array)) == "2 vertebrae to measure from, fewer than 3"


def test_no_scale_from_vertebra_fragments():
    assert spine_scale(image_of(spine_map(), spacing=5.0)) == "0 vertebrae to measure from, fewer than 3"  # 0.125 mL


def test_no_scale_when_the_vertebrae_are_out_of_order():
    array = spine_map()
    t10, l1 = labels.id_of("vertebrae T10"), labels.id_of("vertebrae L1")
    array[10, 1, 1], array[7, 1, 1] = l1, t10
    assert spine_scale(image_of(array)) == "vertebrae out of order (mislabelled spine)"


def test_a_vertebra_is_measured_from_its_largest_piece():
    array = spine_map()
    array[8, 1, 1:3] = labels.id_of("vertebrae T12")  # 2 mL
    array[0, 0, 0] = labels.id_of("vertebrae T12")  # a 1 mL fragment far below it
    scale = spine_scale(image_of(array))
    assert isinstance(scale, SpineScale)
    np.testing.assert_allclose(scale.levels, [19, 18, 17, 16])
    np.testing.assert_allclose(scale.heights, [70, 80, 90, 100])


def test_levels_past_the_ends_use_end_slopes_within_half_and_twice_the_median():
    scale = SpineScale(np.array([0.0, 2.0, 22.0, 42.0, 62.0]), np.array([4.0, 3.0, 2.0, 1.0, 0.0]))  # mm per level 2|20
    # above the top: its own 20 mm per level; below the bottom: 2 mm per level raised to half the median, 10
    np.testing.assert_allclose(to_level(scale, np.array([82.0, -20.0, 12.0])), [-1.0, 6.0, 2.5])


def test_clean_up_drops_out_of_place_pieces_before_stray_ones():
    array = spine_map()
    array[15:20, 0, 0] = LIVER  # levels 6-11, larger than the real liver: the stray rule alone would keep it instead
    image = image_of(array)
    label_map, _, check, warnings = _clean_up(image, None)
    expected = spine_map()
    np.testing.assert_array_equal(sitk.GetArrayFromImage(label_map), expected)
    assert check.dropped_ml == {"liver": 5.0} and warnings == []


def test_clean_up_judges_both_maps_on_the_finer_maps_scale():
    model_grid = spine_map()
    model_grid[19, 0, 0] = LIVER
    label_map = model_grid.copy()
    label_map[np.isin(label_map, list(VERTEBRAE))] = 0  # no spine of its own: its check would be skipped
    cleaned, finer, check, _ = _clean_up(image_of(label_map), image_of(model_grid, spacing=10.0))
    assert not sitk.GetArrayViewFromImage(cleaned)[19].any()
    assert finer is not None and not sitk.GetArrayViewFromImage(finer)[19].any()
    assert check.skipped is None


def test_clean_up_records_and_warns_why_the_check_was_skipped():
    _, _, check, warnings = _clean_up(image_of(np.zeros((4, 4, 4), np.uint16)), None)
    assert check.skipped == "0 vertebrae to measure from, fewer than 3" and check.dropped_ml == {}
    assert warnings == ["Height check skipped: 0 vertebrae to measure from, fewer than 3"]


def test_the_learned_table_names_match_the_labels(tmp_path, monkeypatch):
    assert len(postprocess._load_heights()) > 100
    bad = tmp_path / "heights.json"
    bad.write_text(json.dumps({str(LIVER): {"name": "spleen", "levels": [0, 1]}}))
    monkeypatch.setattr(postprocess, "HEIGHTS_FILE", bad)
    with pytest.raises(ValueError, match="not 'spleen'"):
        postprocess._load_heights()


def test_a_null_bound_in_the_table_is_open(tmp_path, monkeypatch):
    table = tmp_path / "heights.json"
    table.write_text(json.dumps({str(FEMUR): {"name": "left femur", "levels": [24.0, None]}}))
    monkeypatch.setattr(postprocess, "HEIGHTS_FILE", table)
    assert postprocess._load_heights() == {FEMUR: (24.0, np.inf)}


# ---------------------------------------------------------------- a vertebra out of order (to-do 7)


def test_a_vertebra_out_of_order_is_left_out_of_the_scale():
    array = spine_map()
    array[2, 1, 1] = labels.id_of("vertebrae C5")  # 1 mL "C5" below the lumbar spine (an abdomen scan's stray label)
    array[19, 0, 0] = LIVER  # level 7: judged once the scale is there
    scale = spine_scale(image_of(array))
    assert isinstance(scale, SpineScale)
    np.testing.assert_allclose(scale.levels, [19, 18, 17, 16])
    np.testing.assert_allclose(scale.heights, [70, 80, 90, 100])
    assert check(array)[19, 0, 0] == 0


def test_the_longest_run_in_order_is_kept():
    array = spine_map()
    array[np.isin(array, list(VERTEBRAE))] = 0
    for z, name in ((12, "T8"), (11, "T9"), (10, "L4"), (9, "T11"), (8, "T12"), (7, "L1")):  # "L4" between T9 and T11
        array[z, 1, 1] = labels.id_of(f"vertebrae {name}")
    scale = spine_scale(image_of(array))
    assert isinstance(scale, SpineScale)
    np.testing.assert_allclose(scale.levels, [19, 18, 17, 15, 14])


# ---------------------------------------------------------------- second label for dropped pieces (to-do 4)


def test_dropped_pieces_take_their_second_label():
    array = spine_map()
    array[17:19, 0, 0] = LIVER  # levels 8-9: out of place
    second = np.zeros_like(array)
    second[17, 0, 0] = AORTA  # the model's next best there
    second[6:9, 2, 2] = SPLEEN  # the kept liver's: not used
    expected = array.copy()
    expected[17, 0, 0], expected[18, 0, 0] = AORTA, 0  # no second label: background
    np.testing.assert_array_equal(check(array, second=second), expected)


def test_a_relabelled_piece_is_not_judged_again():
    array = spine_map()
    array[19, 0, 0] = LIVER  # level 7
    second = np.zeros_like(array)
    second[19, 0, 0] = SKULL  # out of its own range too (levels -10 to 0)
    assert check(array, second=second)[19, 0, 0] == SKULL


# ---------------------------------------------------------------- arm bones (to-do 5)


def test_the_arm_bones_are_bounded_below_only():
    table = postprocess._load_heights()
    for name in ("left humerus", "right humerus", "left scapula", "right scapula"):
        top, bottom = table[labels.id_of(name)]
        assert top == -np.inf and 15 < bottom < 21  # about T11 to L2


def test_an_arm_bone_below_its_range_is_dropped_above_it_kept(monkeypatch):
    humerus = labels.id_of("left humerus")
    monkeypatch.setitem(postprocess.HEIGHTS, humerus, (-np.inf, 20.6))
    array = spine_map()
    array[12, 0:2, 0] = humerus  # level 14: the humerus
    array[19, 0, 0] = humerus  # level 7, by the head: a raised arm
    array[0, 0, 0] = humerus  # level 26: a forearm by the pelvis
    expected = array.copy()
    expected[0, 0, 0] = 0
    np.testing.assert_array_equal(check(array), expected)


# ---------------------------------------------------------------- left / right (to-do 1)

LEFT_HUMERUS, RIGHT_HUMERUS = labels.id_of("left humerus"), labels.id_of("right humerus")


def body() -> np.ndarray:
    """10 mm voxels from the patient's right (x = 0) to left: the spine at x = 15, a left humerus at x = 25-26."""
    array = np.zeros((3, 3, 31), np.uint16)
    array[1, 1, 15] = labels.id_of("vertebrae L1")
    array[1, 1, 25:27] = LEFT_HUMERUS
    return array


def side_image(array: np.ndarray, flip: bool = False) -> sitk.Image:
    image = sitk.GetImageFromArray(array)
    image.SetSpacing((10.0, 10.0, 10.0))
    if flip:  # numpy x runs to the patient's right: same anatomy stored the other way round
        image.SetDirection((-1, 0, 0, 0, 1, 0, 0, 0, 1))
    return image


def sides(array: np.ndarray, flip: bool = False) -> np.ndarray:
    array, image = array.copy(), side_image(array, flip)
    midline = spine_midline(array, image)
    assert midline is not None
    swap_sides(array, image, midline)
    return array


@pytest.mark.parametrize(("x", "swapped"), [(10, True), (11, False)])  # 50 mm, 40 mm right of the midline
def test_a_piece_far_on_the_other_side_takes_that_sides_label(x, swapped):
    array = body()
    array[1, 1, x] = LEFT_HUMERUS
    expected = array.copy()
    if swapped:
        expected[1, 1, x] = RIGHT_HUMERUS
    np.testing.assert_array_equal(sides(array), expected)


def test_same_sides_stored_the_other_way_round():
    array = body()
    array[1, 1, 5] = LEFT_HUMERUS
    np.testing.assert_array_equal(sides(array[..., ::-1].copy(), flip=True), sides(array)[..., ::-1])


def test_a_piece_reaching_across_the_midline_is_judged_by_its_centre():
    array = body()
    array[1, 0, 8:27] = LEFT_HUMERUS  # from 70 mm right to 110 mm left, beside the spine: centre about 30 mm left
    np.testing.assert_array_equal(sides(array), array)


def test_a_lone_arm_on_the_other_side_is_swapped():
    array = body()
    array[array == LEFT_HUMERUS] = RIGHT_HUMERUS  # the only humerus, on the left
    np.testing.assert_array_equal(sides(array), body())


def test_both_arms_lying_on_one_side_are_kept():
    array = body()
    array[1, 1, 21:23] = RIGHT_HUMERUS  # 60 mm left of the midline, next to the left humerus
    np.testing.assert_array_equal(sides(array), array)


def test_both_sides_of_a_pair_swapped_at_once():
    array = body()
    array[1, 1, 2] = LEFT_HUMERUS  # on the right: becomes the right humerus
    array[1, 1, 4] = RIGHT_HUMERUS
    array[1, 1, 28:30] = RIGHT_HUMERUS  # on the left, beside the left humerus: becomes it
    expected = array.copy()
    expected[1, 1, 2], expected[1, 1, 28:30] = RIGHT_HUMERUS, LEFT_HUMERUS
    np.testing.assert_array_equal(sides(array), expected)


def test_structures_near_the_midline_are_left_alone():
    array = body()
    array[1, 1, 5] = labels.id_of("left lung upper lobe")
    np.testing.assert_array_equal(sides(array), array)


def test_the_mL_swapped_are_reported():
    array, image = body(), side_image(body())
    array[1, 1, 2:4] = LEFT_HUMERUS
    assert swap_sides(array, image, 150.0) == {"left humerus": 2.0}


def test_the_midline_is_the_centre_of_the_vertebrae_and_sacrum():
    array = np.zeros((3, 3, 31), np.uint16)
    array[1, 1, 10] = labels.id_of("vertebrae L5")
    array[0:2, 1, 16] = labels.id_of("sacrum")
    assert spine_midline(array, side_image(array)) == pytest.approx(140.0)  # (100 + 2 × 160) / 3
    assert spine_midline(array, side_image(array, flip=True)) == pytest.approx(-140.0)
    assert spine_midline(np.zeros_like(array), side_image(array)) is None


# ---------------------------------------------------------------- distant pieces (to-do 3)


def distant(array: np.ndarray, spacing=(10.0, 10.0, 10.0), exempt=frozenset()) -> np.ndarray:
    array, image = array.copy(), sitk.GetImageFromArray(array)
    image.SetSpacing(spacing)
    remove_distant_pieces(array, image, exempt)
    return array


def apart(gap: int, label_id: int = AORTA, length: int = 70) -> np.ndarray:
    """A 10-voxel piece and, `gap` voxels on along x from its end, a 1-voxel piece."""
    array = np.zeros((1, 1, length), np.uint16)
    array[0, 0, 0:10] = label_id
    array[0, 0, 9 + gap] = label_id
    return array


@pytest.mark.parametrize(("gap", "kept"), [(10, True), (11, False)])  # 100 mm, 110 mm
def test_pieces_more_than_100_mm_from_the_largest_are_dropped(gap, kept):
    array = apart(gap)
    expected = array.copy() if kept else apart(0)
    np.testing.assert_array_equal(distant(array), expected)


@pytest.mark.parametrize(("spacing", "kept"), [((2.0, 1.0, 1.0), False), ((1.0, 2.0, 2.0), True)])  # 102 mm, 51 mm
def test_distances_are_in_mm(spacing, kept):
    array = apart(51)
    expected = array.copy() if kept else apart(0)
    np.testing.assert_array_equal(distant(array, spacing), expected)


def test_the_distance_is_to_the_nearest_voxel_not_the_centre():
    array = np.zeros((3, 3, 80), np.uint16)
    array[:, :, 0:30] = AORTA  # 270 voxels
    array[1, 1, 36:80] = AORTA  # starts 70 mm away, centre 290 mm away
    np.testing.assert_array_equal(distant(array), array)


@pytest.mark.parametrize("name", ["liver", "costal cartilages", "colon", "airway"])  # stray rule's; in several pieces
def test_structures_in_several_pieces_and_single_piece_organs_are_left_alone(name):
    array = apart(30, labels.id_of(name))
    np.testing.assert_array_equal(distant(array), array)


def test_a_structure_in_one_long_piece_is_kept():
    array = np.zeros((1, 1, 70), np.uint16)
    array[0, 0, 0:60] = AORTA  # 590 mm long
    np.testing.assert_array_equal(distant(array), array)


def test_exempt_structures_are_left_alone():
    array = apart(30)
    np.testing.assert_array_equal(distant(array, exempt=frozenset({AORTA})), array)


def test_each_structures_pieces_are_let_go_of_once_checked():
    array = np.concatenate([apart(20), apart(5, SPLEEN), apart(20, LIVER)])  # far, single-piece, near
    array[0, 0, 60] = labels.id_of("colon")  # left alone (several pieces)
    image = sitk.GetImageFromArray(array)
    image.SetSpacing((10.0, 10.0, 10.0))
    found = Pieces(array)
    for label_id in found.boxes:
        found(label_id)  # as the earlier steps leave them
    remove_distant_pieces(array, image, found=found)
    assert found._found == {}


def test_the_same_pieces_as_a_distance_transform_would_drop(monkeypatch):
    """The surface search against the plain rule: each piece's nearest voxel to the largest piece, from a distance
    transform, on random blobs of two structures with uneven spacing."""
    monkeypatch.setattr(postprocess, "DISTANT_MM", 6.0)
    rng = np.random.default_rng(3)
    blobs = ndimage.uniform_filter(rng.random((24, 28, 32)), 3)
    array = np.where(blobs > 0.6, AORTA, np.where(blobs < 0.4, labels.id_of("left femur"), 0)).astype(np.uint16)
    spacing = (1.5, 0.8, 2.0)  # x, y, z
    expected, dropped = array.copy(), 0
    for label_id in (AORTA, labels.id_of("left femur")):
        pieces, count = ndimage.label(array == label_id, structure=postprocess.CONNECTIVITY)
        main = np.bincount(pieces.ravel())[1:].argmax() + 1
        gap = ndimage.distance_transform_edt(pieces != main, sampling=spacing[::-1])
        nearest = np.asarray(ndimage.minimum(gap, pieces, np.arange(1, count + 1)))
        far = np.r_[False, nearest > 6.0]
        expected[far[pieces]] = 0
        dropped += int(far.sum())
    assert dropped > 5 and 0 < (expected > 0).sum() < (array > 0).sum()  # pieces dropped and kept
    np.testing.assert_array_equal(distant(array, spacing), expected)


# ---------------------------------------------------------------- missing organs (to-do 6)


@pytest.mark.parametrize(("start", "stop", "covered"), [(0, 20, True), (5, 12, True), (6, 12, False), (3, 9, False)])
def test_a_major_organ_is_missing_only_when_the_scan_covers_its_range(start, stop, covered):
    scale = spine_scale(image_of(spine_map()))
    assert isinstance(scale, SpineScale)
    array = spine_map()[start:stop]  # levels 26 - z: the liver's 18-20 must lie a level inside the scan's
    image = image_of(array)
    image.SetOrigin((0.0, 0.0, start * 10.0))
    assert missing_organs(image, scale) == []
    array[array == LIVER] = 0
    image = image_of(array)
    image.SetOrigin((0.0, 0.0, start * 10.0))
    assert missing_organs(image, scale) == (["liver"] if covered else [])


def test_an_organ_split_into_parts_is_not_missing():
    array = spine_map()
    scale = spine_scale(image_of(array))
    assert isinstance(scale, SpineScale)
    array[array == LIVER] = labels.id_of("hepatic vessel")  # all of the liver now its part
    assert missing_organs(image_of(array), scale) == []


def test_an_organ_under_1_mL_is_missing():
    array = spine_map()
    array[array == LIVER] = 0
    array[7, 2, 2] = LIVER  # 1 mL: found
    scale = spine_scale(image_of(array))
    assert isinstance(scale, SpineScale)
    assert missing_organs(image_of(array), scale) == []
    assert missing_organs(image_of(array, spacing=9.0), scale) == ["liver"]  # 0.73 mL


# ---------------------------------------------------------------- lobe pieces

L_UPPER, L_LOWER = labels.id_of("left lung upper lobe"), labels.id_of("left lung lower lobe")
R_UPPER, R_MIDDLE, R_LOWER = (labels.id_of(f"right lung {n} lobe") for n in ("upper", "middle", "lower"))


def lungs() -> np.ndarray:
    """A left upper lobe over a left lower lobe, 10 × 10 × 10 voxels each."""
    array = np.zeros((22, 12, 12), np.uint16)
    array[1:11, 1:11, 1:11] = L_UPPER
    array[11:21, 1:11, 1:11] = L_LOWER
    return array


def lobes_cleaned(array: np.ndarray) -> tuple[np.ndarray, dict[str, float]]:
    array = array.copy()
    return array, relabel_lobe_pieces(array, image_of(array))


def test_a_lobes_piece_inside_another_lobe_takes_its_label():
    array = lungs()
    array[4:6, 4:6, 4:6] = L_LOWER  # across the fissure, inside the upper lobe
    expected = lungs()
    cleaned, moved = lobes_cleaned(array)
    np.testing.assert_array_equal(cleaned, expected)
    assert moved == {"left lung lower lobe": 8.0}  # 8 voxels of 1 mL


def test_a_lobes_largest_piece_and_pieces_outside_the_lungs_stay():
    array = np.zeros((22, 12, 22), np.uint16)
    array[:, :, :12] = lungs()
    array[1:11, 1:11, 11:20] = AORTA  # beside the upper lobe
    array[4:6, 4:6, 11:13] = L_LOWER  # in the aorta, against the upper lobe: under half of what's around it is lobe
    array[16, 4:6, 4:6] = L_UPPER  # a piece of the upper lobe in the lower one: moves
    cleaned, moved = lobes_cleaned(array)
    assert (cleaned[11:21, 1:11, 1:11] == L_LOWER).all()  # the lower lobe (its largest piece) whole, the piece taken in
    assert (cleaned[4:6, 4:6, 11:13] == L_LOWER).all()  # stays
    assert (cleaned[1:11, 1:11, 1:11] == L_UPPER).all()
    assert moved == {"left lung upper lobe": 4.0}


def test_a_lobes_piece_in_empty_space_touching_another_lobe_at_one_edge_stays():
    """Unlabelled voxels count: under half of what's around it is the other lobe, so it isn't inside that lobe."""
    array = np.zeros((22, 12, 30), np.uint16)
    array[:, :, :12] = lungs()
    array[4:6, 4:6, 12:20] = L_LOWER  # in empty space beside the upper lobe, touching it at one end
    cleaned, moved = lobes_cleaned(array)
    assert (cleaned[4:6, 4:6, 12:20] == L_LOWER).all() and not moved


def test_one_lobes_pieces_can_go_to_two_lobes_and_two_lobes_can_swap():
    array = np.zeros((32, 12, 12), np.uint16)
    array[1:11, 1:11, 1:11] = R_UPPER
    array[11:21, 1:11, 1:11] = R_MIDDLE
    array[21:31, 1:11, 1:11] = R_LOWER
    array[4:6, 4:6, 4:6] = R_MIDDLE  # in the upper lobe
    array[25:27, 4:6, 4:6] = R_MIDDLE  # in the lower lobe
    array[14:16, 4:6, 4:6] = R_UPPER  # and an upper-lobe piece in the middle lobe
    cleaned, moved = lobes_cleaned(array)
    assert (cleaned[1:11, 1:11, 1:11] == R_UPPER).all()
    assert (cleaned[11:21, 1:11, 1:11] == R_MIDDLE).all()
    assert (cleaned[21:31, 1:11, 1:11] == R_LOWER).all()
    assert moved == {"right lung middle lobe": 16.0, "right lung upper lobe": 8.0}
    found = Pieces(cleaned)  # the pieces after the moves are those of the map as it now is
    for lobe in (R_UPPER, R_MIDDLE, R_LOWER):
        assert found(lobe)[2] == 1


def test_the_pieces_kept_by_the_clean_up_follow_the_moves():
    array = lungs()
    array[4:6, 4:6, 4:6] = L_LOWER
    found = Pieces(array)
    found(L_UPPER), found(L_LOWER)  # found before the step, kept up to date by it
    relabel_lobe_pieces(array, image_of(array), found)
    for lobe in (L_UPPER, L_LOWER):
        box, pieces, count, _ = found(lobe)
        fresh, fresh_count = ndimage.label(array[box] == lobe, structure=postprocess.CONNECTIVITY)
        assert count == fresh_count == 1
        np.testing.assert_array_equal(pieces, fresh)
        assert box == ndimage.find_objects((array == lobe).astype(np.uint8))[0]


def test_clean_up_relabels_lobe_pieces():
    array = lungs()
    array[4:6, 4:6, 4:6] = L_LOWER
    np.testing.assert_array_equal(sitk.GetArrayFromImage(clean_up(image_of(array), None).image), lungs())


# ---------------------------------------------------------------- the whole clean-up


def test_a_swapped_piece_is_relabelled_before_the_distance_rule():
    array = body()
    array[1, 1, 4:6] = RIGHT_HUMERUS
    array[1, 1, 3] = LEFT_HUMERUS  # by the right humerus, 220 mm from the left one
    expected = array.copy()
    expected[1, 1, 3] = RIGHT_HUMERUS
    np.testing.assert_array_equal(sitk.GetArrayFromImage(clean_up(side_image(array), None).image), expected)


def test_clean_up_warns_about_a_missing_major_organ():
    array = spine_map()
    array[array == LIVER] = 0
    _, _, _, warnings = _clean_up(image_of(array), None)
    assert warnings == ["No liver found, though the scan covers it"]


def test_clean_up_gives_dropped_pieces_their_second_label_on_each_map():
    array = spine_map()
    array[17, 0, 0] = LIVER
    second, finer_second = np.zeros_like(array), np.zeros_like(array)
    second[17, 0, 0], finer_second[17, 0, 0] = AORTA, SPLEEN
    label_map, model_grid, check, _ = _clean_up(
        image_of(array), image_of(array), image_of(second), image_of(finer_second)
    )
    assert sitk.GetArrayViewFromImage(label_map)[17, 0, 0] == AORTA
    assert model_grid is not None and sitk.GetArrayViewFromImage(model_grid)[17, 0, 0] == SPLEEN
    assert check.dropped_ml == {"liver": 1.0}


def test_clean_up_leaves_add_on_labels_to_the_add_ons():
    array = apart(30)
    label_map, _, _, _ = _clean_up(image_of(array), None, from_addons=frozenset({AORTA}))
    np.testing.assert_array_equal(sitk.GetArrayFromImage(label_map), array)


def test_clean_up_swaps_sides_on_both_maps_from_the_finer_maps_midline():
    model_grid = body()
    model_grid[1, 1, 5] = LEFT_HUMERUS
    label_map = model_grid.copy()
    label_map[1, 1, 15] = 0  # no spine of its own: no midline
    cleaned, finer, _, _ = _clean_up(side_image(label_map), side_image(model_grid))
    assert sitk.GetArrayViewFromImage(cleaned)[1, 1, 5] == RIGHT_HUMERUS
    assert finer is not None and sitk.GetArrayViewFromImage(finer)[1, 1, 5] == RIGHT_HUMERUS


# ---------------------------------------------------------------- pieces shared by the steps


def test_kept_pieces_are_what_finding_them_afresh_gives():
    rng = np.random.default_rng(5)
    array = np.where(ndimage.uniform_filter(rng.random((20, 22, 24)), 3) > 0.58, AORTA, 0).astype(np.uint16)
    found = Pieces(array)
    _, _, count, sizes = found(AORTA)
    assert count > 4
    gone = np.zeros(count + 1, bool)
    gone[[1, 3, count]] = True
    found.drop(AORTA, gone)
    box, pieces, count, sizes = found(AORTA)
    fresh, fresh_count = ndimage.label(array[box] == AORTA, structure=postprocess.CONNECTIVITY)
    np.testing.assert_array_equal(pieces, fresh)  # same numbering
    assert count == fresh_count and np.array_equal(sizes[1:], np.bincount(fresh.ravel())[1:])
    given = np.zeros(count + 1, bool)
    given[2] = True
    found.relabel([(AORTA, given, SPLEEN)])
    _, _, spleen_count, spleen_sizes = found(SPLEEN)  # given voxels: found again, in a box holding them
    assert spleen_count == 1 and spleen_sizes[1] == sizes[2] == (array == SPLEEN).sum()
    assert found(AORTA)[2] == count - 1
    exact = ndimage.find_objects(array)
    assert found.boxes == {i + 1: box for i, box in enumerate(exact) if box}  # boxes shrink and grow with the map


def test_a_structure_with_no_pieces_left_has_no_box():
    array = apart(30)
    found = Pieces(array)
    found.drop(AORTA, np.array([False, True, True]))
    assert AORTA not in found.boxes and not array.any()


# ---------------------------------------------------------------- threads


def busy_map() -> tuple[np.ndarray, np.ndarray]:
    """Random blobs of structures every step judges (single-piece organs, limb-girdle pairs, the distance rule's), on
    a spine, 10 mm voxels; and second labels for the height check's drops."""
    rng = np.random.default_rng(11)
    names = ["liver", "spleen", "left kidney", "aorta", "left femur", "right femur", "left humerus", "right humerus"]
    ids = np.array([labels.id_of(name) for name in names], np.uint16)
    blobs, count = ndimage.label(ndimage.uniform_filter(rng.random((20, 16, 40)), 3) > 0.56)
    array = np.zeros(blobs.shape, np.uint16)
    array[blobs > 0] = rng.choice(ids, count + 1)[blobs[blobs > 0]]
    for vertebra, z in VERTEBRAE.items():
        array[z, 8, 20] = vertebra
    second = np.where(array > 0, AORTA, 0).astype(np.uint16)
    return array, second


def test_threads_give_the_same_map_as_one(monkeypatch):
    array, second = busy_map()
    image, second_image = image_of(array), image_of(second)
    scale = spine_scale(image)
    assert isinstance(scale, SpineScale)
    monkeypatch.setattr(postprocess, "THREADS", 1)
    one = clean_up(image, scale, None, second_image)
    monkeypatch.setattr(postprocess, "THREADS", 8)
    eight = clean_up(image, scale, None, second_image)
    expected = sitk.GetArrayFromImage(one.image)
    assert (expected != array).sum() > 50  # every step had work to do
    np.testing.assert_array_equal(sitk.GetArrayFromImage(eight.image), expected)
    assert (eight.dropped_ml, eight.midline) == (one.dropped_ml, one.midline)


def test_each_gives_results_in_the_items_order():
    assert postprocess._each(lambda n: n * 2, [3, 1, 2], size=lambda n: n) == [6, 2, 4]


def test_each_raises_what_a_check_raises():
    def check(n: int) -> int:
        if n == 2:
            raise ValueError("bad")
        return n

    with pytest.raises(ValueError, match="bad"):
        postprocess._each(check, [1, 2, 3], size=lambda n: n)


def test_each_finishes_the_running_checks_before_raising():
    started, finished = threading.Event(), []

    def check(n: int) -> int:
        if n == 0:
            started.wait(5)
            raise ValueError("bad")
        started.set()
        time.sleep(0.3)  # still running when the other check raises
        finished.append(n)
        return n

    with pytest.raises(ValueError, match="bad"):
        postprocess._each(check, [0, 1], size=lambda n: n)  # 1 starts first (larger), 0's result is awaited first
    assert finished == [1]


# ---------------------------------------------------------------- not bone

SKULL = labels.id_of("skull")


def _skull_with_a_head_rest() -> tuple[np.ndarray, np.ndarray]:
    """A skull (bone, 700 HU) with a fatty-marrow part (-60 HU, kept) and a separate head rest also labelled skull
    (foam, -180 HU); the liver (soft tissue) isn't bone and is never judged here."""
    label_map = np.zeros((10, 10, 24), np.uint16)
    ct = np.full(label_map.shape, -1000.0, np.float32)
    label_map[2:8, 2:8, 2:8], ct[2:8, 2:8, 2:8] = SKULL, 700.0
    label_map[2:8, 2:8, 8:10], ct[2:8, 2:8, 8:10] = SKULL, -60.0  # joined to the skull, but its own piece below
    label_map[3:7, 3:7, 17:22], ct[3:7, 3:7, 17:22] = SKULL, -180.0
    label_map[0, 0:3, 0:3], ct[0, 0:3, 0:3] = LIVER, -500.0
    return label_map, ct


def test_bone_pieces_that_are_not_bone_on_the_ct_are_dropped():
    label_map, ct = _skull_with_a_head_rest()
    marrow = label_map.copy()
    marrow[2:8, 2:8, 12:14], ct[2:8, 2:8, 12:14] = SKULL, -60.0  # a separate fatty-marrow piece: bone, kept
    out = sitk.GetArrayFromImage(clean_up(image_of(marrow), None, ct=image_of(ct)).image)
    assert ndimage.label(out == SKULL)[1] == 2  # the skull, and the separate marrow piece
    assert (out[3:7, 3:7, 17:22] == 0).all()  # the head rest
    assert (out[2:8, 2:8, 2:10] == SKULL).all() and (out[2:8, 2:8, 12:14] == SKULL).all()
    assert (out[0, 0:3, 0:3] == LIVER).all()  # not a bone label


def test_without_the_ct_no_piece_is_judged_on_it():
    label_map, _ = _skull_with_a_head_rest()
    out = sitk.GetArrayFromImage(clean_up(image_of(label_map), None).image)
    assert (out[3:7, 3:7, 17:22] == SKULL).all()


def test_the_ct_is_resampled_to_a_finer_model_grid():
    label_map, ct = _skull_with_a_head_rest()
    fine = np.repeat(label_map, 2, axis=0)  # half the slice spacing
    model_grid = image_of(fine)
    model_grid.SetSpacing((10.0, 10.0, 5.0))
    model_grid.SetOrigin((0.0, 0.0, -2.5))  # slice centres either side of the CT's
    _, finer, _, _ = _clean_up(image_of(label_map), model_grid, ct=image_of(ct))
    finer = sitk.GetArrayFromImage(finer)
    assert not (finer[:, 3:7, 17:22] == SKULL).any() and (finer[4:16, 2:8, 2:10] == SKULL).all()


RIB = {name: labels.id_of(name) for name in ("right rib 6", "right rib 7", "left rib 7")}


def ribs_map() -> np.ndarray:
    """Right rib 7 along y, with a stretch in its middle labelled right rib 6, whose own rib runs alongside, apart."""
    array = np.zeros((5, 40, 7), np.uint16)
    array[2, 0:15, 2] = RIB["right rib 7"]
    array[2, 15:18, 2] = RIB["right rib 6"]  # the stretch: touches rib 7's largest piece, apart from rib 6's
    array[2, 18:28, 2] = RIB["right rib 7"]
    array[2, 0:30, 5] = RIB["right rib 6"]
    return array


def test_a_rib_stretch_with_the_next_ribs_number_joins_the_rib_it_lies_along():
    array = ribs_map()
    assert postprocess.renumber_rib_stretches(array) == 1
    assert (array[2, 0:28, 2] == RIB["right rib 7"]).all()
    assert (array[2, 0:30, 5] == RIB["right rib 6"]).all()


def test_rib_pieces_touching_nothing_or_the_other_side_keep_their_number():
    array = ribs_map()
    array[2, 15:18, 2] = 0  # rib 7 now in two pieces with a gap: nothing to renumber
    array[2, 30:33, 2] = RIB["left rib 7"]  # a piece of the left rib touching the right rib 7: not its neighbour
    array[4, 0:20, 6] = RIB["left rib 7"]
    before = array.copy()
    assert postprocess.renumber_rib_stretches(array) == 0
    np.testing.assert_array_equal(array, before)


def test_clean_up_renumbers_rib_stretches():
    image = sitk.GetImageFromArray(ribs_map())
    cleaned = postprocess.clean_up(image, scale=None).image
    assert (sitk.GetArrayFromImage(cleaned)[2, 0:28, 2] == RIB["right rib 7"]).all()
