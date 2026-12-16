import dataclasses
import os
import sys
from pathlib import Path
from types import SimpleNamespace
from typing import ClassVar

import numpy as np
import psutil
import pytest
import SimpleITK as sitk
import torch

from holo import devices
from holo.ct_input import ras_affine
from holo.models import SegmentationModel
from holo.processing.texturing import Tissue, tissue_of
from holo.segmentation import addons, labels
from holo.segmentation.addons import (
    ADDONS,
    CIRCULATORY,
    AbdominalArteriesAddOn,
    AirwayWallAddOn,
    BrainRegionsAddOn,
    CoronaryArteriesAddOn,
    HeadGlandsAddOn,
    HeartChambersAddOn,
    KidneyAddOn,
    LiverAddOn,
    LungVesselsAddOn,
    TotalSegmentatorAddOn,
    VenousSinusesAddOn,
    sharing_runs,
)
from holo.segmentation.engines.nv_segment_ct.inference import buffer_device

ID = {name: labels.id_of(name) for name in ("liver", "spleen", "left kidney", "right kidney", "colon", "aorta")}
LEFT_CYST, RIGHT_CYST, VESSEL = (labels.id_of(n) for n in ("left kidney cyst", "right kidney cyst", "hepatic vessel"))
SPACING = (1.0, 1.0, 2.0)  # 2 µL voxels: 1000 voxels = 2 mL
TILTED = np.array(sitk.VersorTransform((0.1, 0.2, 1.0), 0.3).GetMatrix())
CPU = devices.setup("cpu")
GPU = dataclasses.replace(CPU, device=torch.device("cuda"))  # stands in for a GPU (nothing runs on it here)


def image(array: np.ndarray, direction=TILTED) -> sitk.Image:
    result = sitk.GetImageFromArray(array)
    result.SetSpacing(SPACING)
    result.SetOrigin((-50.0, 20.0, 300.0))
    result.SetDirection(tuple(direction))
    return result


def base_map() -> np.ndarray:
    """[Z, Y, X]: liver, spleen, both kidneys (each with an NV-Segment-CT cyst), colon, aorta."""
    m = np.zeros((20, 40, 40), np.uint16)
    m[:10, :20, :] = ID["liver"]  # 8000 voxels = 16 mL
    m[10:, :10, :10] = ID["spleen"]
    m[10:, 20:30, :12] = ID["left kidney"]  # 1200 voxels = 2.4 mL
    m[10:, 20:30, 28:] = ID["right kidney"]
    m[10, 20, 0], m[10, 20, 39] = LEFT_CYST, RIGHT_CYST
    m[10:, 35:, :] = ID["colon"]
    m[10:, 12:18, 18:22] = ID["aorta"]
    return m


@pytest.fixture
def predict(monkeypatch):
    """The model replaced: each crop gets `predict.output` inside its box; each call is recorded. Specks are kept, so
    single voxels stand for structures (test_specks_are_left_to_the_base_map has the real size)."""
    state = SimpleNamespace(calls=[], fail_on_gpu=False, fail_on_cpu=False, output=np.zeros((20, 40, 40), np.uint8))

    def fake(addon, ct, box, device):
        state.calls.append({"addon": addon, "box": box, "device": device, "handling": sys.exc_info()[1]})
        if state.fail_on_gpu and device.type != "cpu":
            raise RuntimeError("out of memory")
        if state.fail_on_cpu and device.type == "cpu":
            raise RuntimeError("broken scan")
        return state.output[box]

    monkeypatch.setattr(TotalSegmentatorAddOn, "segment_box", fake)
    monkeypatch.setattr(addons, "MIN_PIECE_ML", 0.0)
    return state


class FakePredictor:
    """Stands in for nnU-Net's predictor: records its settings, and "segments" voxels over 50."""

    made: ClassVar[list] = []

    def __init__(self, **kwargs) -> None:
        self.settings, self.inputs = kwargs, []
        FakePredictor.made.append(self)

    def initialize_from_trained_model_folder(self, folder, use_folds, checkpoint_name) -> None:
        self.folder, self.folds, self.checkpoint = folder, use_folds, checkpoint_name

    def predict_single_npy_array(self, data, properties):
        self.inputs.append((data, properties))
        return (data[0] > 50).astype(np.uint8)


@pytest.fixture
def fake_nnunet(monkeypatch):
    import nnunetv2.inference.predict_from_raw_data as nnunet
    import totalsegmentator.nnunet  # patches nnU-Net's predictor when imported: before the fake goes in

    FakePredictor.made = []
    monkeypatch.setattr(nnunet, "nnUNetPredictor", FakePredictor)
    monkeypatch.setattr(addons, "_PREDICTORS", {})  # none kept from other tests
    # The task's results folder, as TotalSegmentator names it; its own lookup needs the downloaded weights
    monkeypatch.setattr(
        totalsegmentator.nnunet, "get_output_folder", lambda *task: "results/" + "/".join(map(str, task))
    )
    return FakePredictor


def ready(addon_class, device=CPU):
    addon = addon_class()
    addon.device = device
    return addon


def test_names_and_settings_resolve():
    kidney, liver = KidneyAddOn, LiverAddOn
    assert kidney.crop_ids == {ID[n] for n in ("left kidney", "right kidney", "liver", "spleen", "colon")}
    assert kidney.outputs == {1: LEFT_CYST, 2: RIGHT_CYST} and liver.outputs == {1: VESSEL}  # tumour (2) dropped
    assert liver.crop_ids == {ID["liver"]} and (kidney.margin, liver.margin) == ([10] * 3, [20] * 3)
    assert (kidney.task_id, liver.task_id) == (789, 8)
    assert kidney.config["resample"] == [1.5] * 3 and liver.config["resample"] is None
    assert all(set(a.outputs.values()) <= set(labels.BY_ID) for a in (KidneyAddOn, LiverAddOn))


def test_crop_mask_is_exactly_the_crop_organs_with_their_parts():
    m = base_map()
    mask = ready(KidneyAddOn).crop_mask(image(m))
    assert mask.dtype == np.uint8
    np.testing.assert_array_equal(mask, np.isin(m, list(labels.family(*KidneyAddOn.crop_ids))))
    assert not mask[m == ID["aorta"]].any() and mask[m == LEFT_CYST].all()  # the kidney's cyst is the kidney


def test_crop_mask_leaves_out_stray_scraps_but_keeps_real_pieces():
    """A scrap of liver far away would stretch the crop over the whole scan; a colon in two big pieces keeps both."""
    m = base_map()
    m[10:, 35:, 18:22] = 0  # the colon cut in two (180 and 162 voxels)
    m[19, 39, 39] = ID["liver"]  # one stray voxel of liver
    mask = ready(KidneyAddOn).crop_mask(image(m))
    assert mask[m == ID["colon"]].all() and mask[m == ID["spleen"]].all()
    assert not mask[19, 39, 39] and mask[m == ID["liver"]].sum() == (m == ID["liver"]).sum() - 1


def test_ras_affine_maps_each_voxel_to_its_world_position():
    ct = image(np.zeros((6, 5, 4), np.int16))  # oblique and anisotropic
    for i, j, k in [(0, 0, 0), (3, 1, 4), (2, 4, 5)]:
        lps = np.array(ct.TransformIndexToPhysicalPoint((i, j, k)))
        np.testing.assert_allclose((ras_affine(ct) @ [i, j, k, 1])[:3], lps * [-1, -1, 1])


def test_segment_box_feeds_the_model_as_totalsegmentator_does_and_puts_its_labels_back(fake_nnunet):
    """No resampling (the liver task): the crop reaches the model in RAS canonical order, [C, Z, Y, X] float32 with the
    spacing reversed, as nnU-Net's reader gives it; its labels come back on the crop's voxels."""
    rng = np.random.default_rng(0)
    array = rng.integers(0, 100, (20, 40, 40)).astype(np.int16)
    ct = image(array, direction=np.eye(3).ravel())  # LPS axes: RAS canonical flips the first two
    box = (slice(2, 12), slice(5, 30), slice(0, 33))
    found = ready(LiverAddOn).segment_box(ct, box, torch.device("cpu"))
    np.testing.assert_array_equal(found, array[box] > 50)
    ((data, properties),) = fake_nnunet.made[0].inputs
    assert data.dtype == np.float32 and data.shape == (1, 10, 25, 33)
    np.testing.assert_array_equal(data[0], array[box][:, ::-1, ::-1])
    np.testing.assert_allclose(properties["spacing"], SPACING[::-1])


def test_segment_box_resamples_to_the_task_spacing_and_back(fake_nnunet):
    array = np.zeros((20, 40, 40), np.int16)
    array[4:16, 10:30, 10:30] = 100
    ct = image(array)  # oblique
    box = (slice(0, 20), slice(0, 40), slice(0, 40))
    found = ready(KidneyAddOn).segment_box(ct, box, torch.device("cpu"))
    ((_, properties),) = fake_nnunet.made[0].inputs
    np.testing.assert_allclose(properties["spacing"], [1.5] * 3)  # the kidney task's
    assert found.shape == array.shape
    expected = array > 50
    assert 2 * (found.astype(bool) & expected).sum() / (found.sum() + expected.sum()) > 0.95


def test_predictor_gets_the_task_settings_and_is_kept(fake_nnunet):
    addon = ready(KidneyAddOn)
    cpu = addon.predictor(torch.device("cpu"))
    assert addon.predictor(torch.device("cpu")) is cpu  # loaded once
    assert cpu.folder == "results/789/nnUNetTrainer_DASegOrd0_NoMirroring/nnUNetPlans/3d_fullres"
    assert (cpu.folds, cpu.checkpoint) == ([0], "checkpoint_final.pth")
    assert cpu.settings | {"device": None} == {
        "tile_step_size": 0.5, "use_gaussian": True, "use_mirroring": False, "perform_everything_on_device": True,
        "device": None, "verbose": False, "verbose_preprocessing": False, "allow_tqdm": False,
    }  # fmt: skip
    assert addon.predictor(torch.device("meta")) is not cpu and len(fake_nnunet.made) == 2  # one per device


def test_kidney_merge(predict):
    m = base_map()
    predict.output[12, 22, 2], predict.output[12, 22, 35] = 1, 2  # add-on cysts, left and right
    merged = ready(KidneyAddOn).run(image(predict.output), image(m))
    assert merged is not None
    expected = m.copy()
    expected[10, 20, 0], expected[10, 20, 39] = ID["left kidney"], ID["right kidney"]  # NV cysts back to kidney
    expected[12, 22, 2], expected[12, 22, 35] = LEFT_CYST, RIGHT_CYST
    np.testing.assert_array_equal(sitk.GetArrayFromImage(merged), expected)


def test_liver_merge(predict):
    m = base_map()
    predict.output[2, 5, 5] = 1  # vessel inside the liver
    predict.output[12, 14, 20] = 1  # vessel over the aorta: the add-on wins where it finds a structure
    predict.output[3, 6, 6] = 2  # liver tumour: dropped
    ct = image(predict.output)
    merged = ready(LiverAddOn).run(ct, image(m))
    assert merged is not None
    expected = m.copy()
    expected[2, 5, 5] = expected[12, 14, 20] = VESSEL
    np.testing.assert_array_equal(sitk.GetArrayFromImage(merged), expected)
    assert merged.GetPixelID() == sitk.sitkUInt16 and merged.GetDirection() == ct.GetDirection()


def test_hand_back_gives_the_replaced_structures_to_their_parent():
    m = base_map()
    m[5, 5, 5] = VESSEL
    kidney = sitk.GetArrayFromImage(ready(KidneyAddOn).hand_back(image(m)))
    liver = sitk.GetArrayFromImage(ready(LiverAddOn).hand_back(image(m)))
    assert (kidney[10, 20, 0], kidney[10, 20, 39], kidney[5, 5, 5]) == (ID["left kidney"], ID["right kidney"], VESSEL)
    assert (liver[10, 20, 0], liver[5, 5, 5]) == (LEFT_CYST, ID["liver"])


def test_both_addons_in_table_order(predict):
    m = base_map()
    ct = image(m)
    predict.output[12, 22, 2] = 1  # read as a left cyst by the kidney add-on, a vessel by the liver add-on
    for name in ("kidney", "liver"):  # in table order
        merged = ready(ADDONS[name]).run(ct, image(m))
        assert merged is not None
        m = sitk.GetArrayFromImage(merged)
    assert m[12, 22, 2] == VESSEL and m[10, 20, 0] == ID["left kidney"]


@pytest.mark.parametrize(
    ("addon_class", "organ_voxels", "runs"),
    [
        (LiverAddOn, {"liver": 999}, False),  # 1.998 mL
        (LiverAddOn, {"liver": 1000}, True),  # exactly 2 mL
        (LiverAddOn, {}, False),  # missing
        (KidneyAddOn, {"left kidney": 1000, "right kidney": 10}, True),  # one kidney is enough
        (KidneyAddOn, {"left kidney": 999, "right kidney": 999}, False),  # each under 2 mL
    ],
)
def test_skipped_under_2_ml(predict, addon_class, organ_voxels, runs):
    flat = np.zeros(20 * 40 * 40, np.uint16)
    start = 0
    for name, n in organ_voxels.items():
        flat[start : start + n] = ID[name]
        start += n
    m = flat.reshape(20, 40, 40)
    result = ready(addon_class).run(image(m), image(m))
    assert (result is not None) == runs and bool(predict.calls) == runs


def test_crop_box_is_the_crop_organs_plus_the_margin_in_mm():
    m = np.zeros((40, 60, 60), np.uint16)
    m[20:25, 30:35, 30:35] = ID["liver"]
    m[0, 0, 59] = ID["aorta"]  # not a crop organ
    # The liver task's 20 mm: 10 slices of 2 mm, 20 voxels of 1 mm, cut at the scan's edge.
    assert ready(LiverAddOn).crop_box(image(m)) == (slice(10, 35), slice(10, 55), slice(10, 55))
    assert ready(LiverAddOn).crop_box(image(np.zeros_like(m))) is None


def test_no_crop_organ_no_prediction(predict):
    predict.output[...] = 1
    found = ready(LiverAddOn).predict(image(base_map()), image(np.zeros((20, 40, 40), np.uint16)))
    assert not sitk.GetArrayViewFromImage(found).any() and not predict.calls


def test_gpu_failure_retried_once_on_the_cpu(predict):
    predict.fail_on_gpu = True
    predict.output[2, 5, 5] = 1
    merged = ready(LiverAddOn, GPU).run(image(base_map()), image(base_map()))
    assert merged is not None
    assert [c["device"] for c in predict.calls] == [torch.device("cuda"), torch.device("cpu")]
    assert predict.calls[1]["handling"] is None  # retried after the except block, so the failed attempt can be freed
    assert sitk.GetArrayViewFromImage(merged)[2, 5, 5] == VESSEL


def test_cpu_failure_propagates(predict):
    predict.fail_on_cpu = True
    with pytest.raises(RuntimeError, match="broken scan"):  # the pipeline records it and keeps the base map
        ready(LiverAddOn).run(image(base_map()), image(base_map()))
    assert len(predict.calls) == 1


@pytest.fixture
def weights(monkeypatch, tmp_path):
    """Weights folder in tmp_path; the download replaced by one that writes a checkpoint (or raises)."""
    state = SimpleNamespace(downloads=[], fail=False, error=None, licence="missing_license")

    def download(task_id):
        state.downloads.append(task_id)
        if state.fail:
            raise ConnectionError("offline")
        if state.error:
            raise state.error
        folder = tmp_path / addons.TASK_ID_WEIGHTS_CONFIGS[task_id]["foldername"] / "fold_0"
        folder.mkdir(parents=True)
        (folder / "checkpoint_final.pth").touch()

    monkeypatch.setattr(addons, "get_weights_dir", lambda: tmp_path)
    monkeypatch.setattr(addons, "download_pretrained_weights", download)
    monkeypatch.setattr(addons, "has_valid_license_offline", lambda: (state.licence, ""))
    return state


def test_prepare_downloads_once(weights):
    assert LiverAddOn().prepare(CPU) and LiverAddOn().prepare(CPU)
    assert weights.downloads == [8]


def test_prepare_replaces_an_interrupted_download(weights):
    (LiverAddOn().weights_dir() / "fold_0").mkdir(parents=True)  # no checkpoint
    assert LiverAddOn().prepare(CPU) and weights.downloads == [8]


def test_prepare_offline_makes_the_addon_unavailable(weights):
    weights.fail = True
    assert LiverAddOn().prepare(CPU) is False


def test_licensed_addon_without_a_licence_is_unavailable_and_downloads_nothing(weights):
    assert CoronaryArteriesAddOn.licensed and not LiverAddOn.licensed
    assert CoronaryArteriesAddOn().prepare(CPU) is False and weights.downloads == []


def test_licensed_addon_downloads_with_a_licence(weights):
    weights.licence = "yes"
    assert CoronaryArteriesAddOn().prepare(CPU) and weights.downloads == [CoronaryArteriesAddOn.task_id]


def test_licence_rejected_on_download_makes_the_addon_unavailable(weights):
    weights.licence, weights.error = "yes", SystemExit(1)  # TotalSegmentator exits on a licence its server rejects
    assert CoronaryArteriesAddOn().prepare(CPU) is False


def test_licence_from_settings_is_saved_privately_and_unlocks_the_download(weights, monkeypatch, tmp_path):
    import json

    from totalsegmentator import config

    monkeypatch.setenv("TOTALSEG_HOME_DIR", str(tmp_path / "totalseg"))
    monkeypatch.setenv("HOLO_TOTALSEG_LICENSE", "aca_ABCDEFGHIJ1234")
    monkeypatch.setattr(addons, "has_valid_license_offline", config.has_valid_license_offline)  # the real check
    assert CoronaryArteriesAddOn().prepare(CPU) and weights.downloads == [CoronaryArteriesAddOn.task_id]
    saved = tmp_path / "totalseg" / "config.json"
    assert json.loads(saved.read_text())["license_number"] == "aca_ABCDEFGHIJ1234"
    assert saved.stat().st_mode & 0o777 == 0o600


def test_free_addons_never_touch_the_licence(weights, monkeypatch, tmp_path):
    monkeypatch.setenv("TOTALSEG_HOME_DIR", str(tmp_path / "totalseg"))
    monkeypatch.setenv("HOLO_TOTALSEG_LICENSE", "aca_ABCDEFGHIJ1234")
    assert LiverAddOn().prepare(CPU) and not (tmp_path / "totalseg" / "config.json").exists()


def test_circulatory_addons_write_only_the_heart_and_vessels():
    for name in CIRCULATORY:
        written = {labels.name_of(i) for i in ADDONS[name].outputs.values()}
        assert written and all(tissue_of(n) in (Tissue.artery, Tissue.vein, Tissue.heart) for n in written), name
    assert LungVesselsAddOn.outputs == {3: labels.id_of("lung arteries"), 4: labels.id_of("lung veins")}  # no airways


def test_lung_vessels_merge_leaves_the_base_airway(predict):
    m = base_map()
    m[0, 0, 0] = labels.id_of("airway")
    predict.output[0, 0, 0] = 1  # its own airway: not kept
    predict.output[5, 25, 5] = 3  # lung arteries
    predict.output[5, 25, 6] = 4  # lung veins
    m[:2, 20:30, :10] = labels.id_of("left lung upper lobe")  # 200 voxels: under 2 mL
    m[2:10, 20:40, :] = labels.id_of("right lung lower lobe")  # 6400 voxels
    merged = sitk.GetArrayFromImage(ready(LungVesselsAddOn).run(image(m), image(m)))
    assert merged[0, 0, 0] == labels.id_of("airway")  # inside the crop (3 mm around the lobes), not written
    assert (merged[5, 25, 5], merged[5, 25, 6]) == (labels.id_of("lung arteries"), labels.id_of("lung veins"))


def test_heart_side_addons_never_write_over_the_heart(predict):
    heart, pv, veins = labels.id_of("heart"), labels.id_of("pulmonary vein"), labels.id_of("lung veins")
    m = base_map()
    m[2:10, 20:40, :] = labels.id_of("right lung lower lobe")  # 6400 voxels: enough to run
    m[0:4, 0:20, 0:20] = heart  # 1600 voxels: 3.2 mL, enough for the heart add-ons to run
    m[0, 30, 30] = pv
    predict.output[0, 0:2, 0:2] = 4  # lung veins over the heart (its left atrium): stays heart
    predict.output[3, 25, 0] = 4  # in the lung: written
    merged = sitk.GetArrayFromImage(ready(LungVesselsAddOn).run(image(m), image(m)))
    assert (merged[0, 0:2, 0:2] == heart).all() and merged[3, 25, 0] == veins
    assert merged[0, 30, 30] == veins  # the base pulmonary vein becomes lung veins
    assert sitk.GetArrayFromImage(LungVesselsAddOn().hand_back(image(m)))[0, 30, 30] == veins


def test_pieces_far_from_the_organ_are_dropped_own_and_absorbed(predict):
    """Lung vessels keep only pieces within 15 mm of the lungs (SPACING 1 x 1 x 2 mm): their own and the base
    pulmonary veins they take over (amos_0124: a "pulmonary vein" by the hip)."""
    pv, veins, arteries = (labels.id_of(n) for n in ("pulmonary vein", "lung veins", "lung arteries"))
    m = base_map()
    m[2:10, 20:40, :] = labels.id_of("right lung lower lobe")  # z 4-20 mm, y 20-40 mm
    m[11, 25, 5] = pv  # 4 mm below the lung: near
    m[19, 2, 2] = pv  # 20 mm below it, 18 mm to its side: far
    predict.output[3, 25, 0] = 3  # in the lung: kept
    merged = sitk.GetArrayFromImage(ready(LungVesselsAddOn).run(image(m), image(m)))
    assert merged[11, 25, 5] == veins and merged[19, 2, 2] == 0
    assert merged[3, 25, 0] == arteries


def test_second_labels_keep_what_the_merge_took_over_only_within_its_reach(predict):
    """The height check gives dropped pieces their second labels: a "pulmonary vein" there becomes lung veins, which
    the distance rule leaves alone (an add-on label), so it is kept only within the reach, on either grid."""
    pv, veins, spleen = (labels.id_of(n) for n in ("pulmonary vein", "lung veins", "spleen"))
    m = base_map()
    m[2:10, 20:40, :] = labels.id_of("right lung lower lobe")  # z 4-20 mm, y 20-40 mm
    predict.output[3, 25, 0] = 4  # a lung vein the add-on writes: lung veins are in the map, so exempt
    addon = ready(LungVesselsAddOn)
    assert sitk.GetArrayFromImage(addon.run(image(m), image(m)))[3, 25, 0] == veins
    second = np.zeros_like(m)
    second[11, 25, 5] = pv  # 4 mm below the lung: near
    second[19, 2, 2] = pv  # 20 mm below it, 18 mm to its side: far (the pelvis, on a real scan)
    second[15, 5, 5] = spleen  # not the add-on's: left alone
    given = sitk.GetArrayFromImage(addon.second_labels(image(second)))
    assert (given[11, 25, 5], given[19, 2, 2], given[15, 5, 5]) == (veins, 0, spleen)
    finer = np.zeros((40, 80, 80), np.uint16)  # the model grid: half the spacing, voxel 2i on voxel i's centre
    finer[22, 50, 10], finer[38, 4, 4] = pv, pv
    fine = image(finer)
    fine.SetSpacing(tuple(s / 2 for s in SPACING))
    given = sitk.GetArrayFromImage(addon.second_labels(fine))
    assert (given[22, 50, 10], given[38, 4, 4]) == (veins, 0)


def test_second_labels_lose_taken_over_structures_when_nothing_was_near(predict):
    m = base_map()
    m[2:10, 20:40, :] = labels.id_of("right lung lower lobe")
    addon = ready(LungVesselsAddOn)
    addon.run(image(m), image(m))
    addon.reach = addons._cropped(np.zeros(m.shape, bool), image(m))  # as when the merge found no main pieces
    second = np.zeros_like(m)
    second[11, 25, 5] = labels.id_of("pulmonary vein")
    assert sitk.GetArrayFromImage(addon.second_labels(image(second)))[11, 25, 5] == 0


def test_second_labels_of_an_addon_that_takes_nothing_over_are_only_handed_back(predict):
    m = base_map()
    m[10, 20, 0] = LEFT_CYST
    addon = ready(KidneyAddOn)
    assert sitk.GetArrayFromImage(addon.second_labels(image(m)))[10, 20, 0] == ID["left kidney"]


def test_coronary_pieces_more_than_10_mm_from_the_heart_are_left_to_the_base_map(predict):
    heart, coronary = labels.id_of("heart"), labels.id_of("coronary arteries")
    value = next(iter(CoronaryArteriesAddOn.outputs))
    m = base_map()
    m[0:4, 0:20, 0:20] = heart  # 1600 voxels: 3.2 mL
    predict.output[0, 5, 25] = value  # 6 mm from the heart: kept
    predict.output[0, 5, 35] = value  # 16 mm (inside the 20 mm crop): dropped
    merged = sitk.GetArrayFromImage(ready(CoronaryArteriesAddOn).run(image(m), image(m)))
    assert merged[0, 5, 25] == coronary
    assert merged[0, 5, 35] == m[0, 5, 35]


def test_touching_keeps_whole_pieces_with_a_voxel_in_the_region():
    mask = np.zeros((5, 5, 10), bool)
    mask[2, 2, 0:4] = True  # one piece, its end in the region
    mask[2, 2, 7:9] = True  # another, outside it
    region = np.zeros_like(mask)
    region[2, 2, 0] = True
    kept = addons.touching(mask, region)
    assert kept[2, 2, 0:4].all() and not kept[2, 2, 7:9].any()


def test_specks_are_left_to_the_base_map(predict, monkeypatch):
    monkeypatch.setattr(addons, "MIN_PIECE_ML", 0.05)  # 25 voxels of 2 µL
    m = base_map()
    m[2:10, 20:40, :] = labels.id_of("right lung lower lobe")
    predict.output[3:6, 22:25, 2:5] = 3  # 27 voxels: kept
    predict.output[3:5, 30:33, 30:34] = 3  # 24 voxels: a speck
    predict.output[8, 35, 35] = 4  # a lone voxel
    merged = sitk.GetArrayFromImage(ready(LungVesselsAddOn).run(image(m), image(m)))
    assert (merged[3:6, 22:25, 2:5] == labels.id_of("lung arteries")).all()
    assert (merged[3:5, 30:33, 30:34] == labels.id_of("right lung lower lobe")).all()
    assert merged[8, 35, 35] == labels.id_of("right lung lower lobe")


def test_small_kidney_cysts_are_kept(predict, monkeypatch):
    monkeypatch.setattr(addons, "MIN_PIECE_ML", 0.05)  # 25 voxels of 2 µL
    m = base_map()
    predict.output[12, 22, 2] = 1  # one voxel: a speck for the vessel add-ons, a small cyst here
    merged = sitk.GetArrayFromImage(ready(KidneyAddOn).run(image(m), image(m)))
    assert merged[12, 22, 2] == LEFT_CYST


def test_addon_without_crop_organs_runs_on_the_whole_scan(predict):
    assert AbdominalArteriesAddOn.crop_ids == frozenset()
    ready(AbdominalArteriesAddOn).run(image(base_map()), image(base_map()))  # the kidneys make it run
    (call,) = predict.calls
    assert call["box"] == (slice(0, 20), slice(0, 40), slice(0, 40)) and call["addon"].task == "renal_arteries"


def test_describe():
    assert KidneyAddOn().describe() | {"totalsegmentator": "x"} == {
        "addon": "kidney", "totalsegmentator": "x", "task": "kidney_cysts", "task_id": 789
    }  # fmt: skip


def test_mps_free_memory_is_capped_by_the_system(monkeypatch):
    mps = dataclasses.replace(CPU, device=torch.device("mps"))
    monkeypatch.setattr(torch.mps, "recommended_max_memory", lambda: 12 * devices.GB)
    monkeypatch.setattr(torch.mps, "driver_allocated_memory", lambda: 1 * devices.GB)
    monkeypatch.setattr(torch.mps, "empty_cache", lambda: None)  # the real one needs an MPS backend (CI has none)
    monkeypatch.setattr(psutil, "virtual_memory", lambda: SimpleNamespace(available=6 * devices.GB))
    assert mps.free_gb() == 6.0
    assert buffer_device(5.0, mps, 2.0) == mps.device  # unified memory: moving the buffer to RAM saves nothing


# ---------------------------------------------------------------- slow: real models

REFERENCE = Path(
    os.environ.get("HOLO_ADDON_REFERENCE", "/cs/student/ug/2025/jborrajo/holorepo-gpu/engine_evals/addon_labels")
)
# Public CTs (KiTS23 case 82, MSD Task08 hepatic vessel 10) as <name>.nii.gz; kept out of the repo for size.
SCANS = Path(os.environ.get("HOLO_TEST_SCANS", "")).expanduser()


@pytest.mark.slow
@pytest.mark.parametrize(
    ("scan", "name", "reference", "ids"),
    [
        ("kits23_case_00082", "kidney", "kidney_cysts/addon_only", (LEFT_CYST, RIGHT_CYST)),
        ("msd_hepatic_hepaticvessel_010", "liver", "liver_vessels/final", (VESSEL,)),
    ],
)
def test_addon_end_to_end(scan, name, reference, ids):
    """NV-Segment-CT then the add-on on a real scan. Against the demo's add-on output when it is reachable (cream, or
    $HOLO_ADDON_REFERENCE): an early warning, printed, not a pass condition (the crops differ)."""
    from holo.segmentation.engines import ENGINES
    from holo.timing import StageTimer

    if not (SCANS / f"{scan}.nii.gz").is_file():
        pytest.skip(f"set HOLO_TEST_SCANS to a folder with {scan}.nii.gz")
    device = devices.setup()
    ct = sitk.Cast(sitk.ReadImage(str(SCANS / f"{scan}.nii.gz")), sitk.sitkInt16)
    engine = ENGINES[SegmentationModel.nv_segment_ct]()
    engine.load(device)
    base = engine.segment(ct, StageTimer(device)).labels
    addon = ADDONS[name]()
    assert addon.prepare(device)
    merged = addon.run(ct, base)
    assert merged is not None and merged.GetSize() == ct.GetSize() and merged.GetDirection() == ct.GetDirection()
    ours = np.isin(sitk.GetArrayViewFromImage(merged), ids)
    assert ours.any()
    path = REFERENCE / reference / f"{scan}.nii.gz"
    if path.is_file():
        ref = np.isin(sitk.GetArrayFromImage(sitk.ReadImage(str(path))), ids)  # a copy: a view would outlive its image
        dice = 2 * (ours & ref).sum() / (ours.sum() + ref.sum())
        agreement = 100 * (ours == ref).mean()
        print(f"{scan} {name}: Dice {dice:.3f} vs the demo, voxel agreement {agreement:.4f}%")


# ---------------------------------------------------------------- structure add-ons

HEART = labels.id_of("heart")
CHAMBER = {n: labels.id_of(n) for n in ("myocardium", "left atrium", "left ventricle", "pulmonary artery")}


def heart_map() -> np.ndarray:
    """[Z, Y, X]: base_map with a 3.2 mL heart beside the aorta and a lung lobe above it."""
    m = base_map()
    m[0:4, 0:20, 20:40] = HEART
    m[4:10, 0:20, 20:40] = labels.id_of("right lung lower lobe")
    return m


def test_heart_chambers_write_only_over_the_heart_and_empty_space(predict):
    m = heart_map()
    m[0, 0, 20] = labels.id_of("left atrial appendage")
    predict.output[0:4, 0:20, 20:30] = 2  # left atrium, inside the heart: written
    predict.output[0:4, 0:20, 30:40] = 3  # left ventricle
    predict.output[5, 5, 25] = 3  # over the lung: stays lung
    predict.output[2, 12:18, 18:22] = 7  # pulmonary artery: over the heart, not over the liver beside it
    merged = sitk.GetArrayFromImage(ready(HeartChambersAddOn).run(image(m), image(m)))
    assert (merged[0:4, 0:12, 22:30] == CHAMBER["left atrium"]).all()
    assert merged[0, 0, 20] == CHAMBER["left atrium"]  # the atrial appendage joins the atrium
    assert merged[5, 5, 25] == labels.id_of("right lung lower lobe")
    assert merged[2, 12, 18] == ID["liver"] and merged[2, 12, 21] == CHAMBER["pulmonary artery"]


def test_the_heart_beyond_the_chambers_goes_to_the_nearest_one(predict):
    """Where the base heart is larger than the chambers, each voxel joins the nearest; over 10 mm away it goes, so
    no heart of its own is left."""
    m = heart_map()
    m[0:4, 0:20, 0:12] = 0  # no liver beside it: the heart's own space
    m[0:4, 0:20, 0:20] = HEART
    predict.output[0:4, 2:20, 22:30] = 2  # left atrium
    predict.output[0:4, 2:20, 30:40] = 3  # left ventricle
    merged = sitk.GetArrayFromImage(ready(HeartChambersAddOn).run(image(m), image(m)))
    assert (merged[0:4, 0:2, 22:30] == CHAMBER["left atrium"]).all()  # a rim beside the atrium
    assert (merged[0:4, 0:2, 31:40] == CHAMBER["left ventricle"]).all()
    assert (merged[0:4, 5:20, 13:22] == CHAMBER["left atrium"]).all()  # within 10 mm of it
    assert (merged[0:4, 5:20, 0:10] == 0).all()  # further: a stray scrap
    assert not (merged == HEART).any()


def test_the_heart_stays_whole_when_no_chamber_survives(predict):
    """With no chamber written (none found, or all dropped as specks or out of reach), the appendage it absorbs (as
    left atrium) is the only structure: filling would give it the whole heart. The base heart stays instead, and its
    second labels keep it."""
    m = heart_map()
    m[0, 0, 20] = labels.id_of("left atrial appendage")
    predict.output[19, 39, 0] = 2  # a lone left atrium far from the heart: out of reach, so nothing is written
    chambers = ready(HeartChambersAddOn)
    merged = sitk.GetArrayFromImage(chambers.run(image(m), image(m)))
    assert merged[0, 0, 20] == CHAMBER["left atrium"]  # the appendage still joins the atrium
    assert (merged[0:4, 1:20, 20:40] == HEART).all() and merged[19, 39, 0] == m[19, 39, 0]
    assert not chambers.filled
    second = sitk.GetArrayFromImage(chambers.second_labels(image(m)))
    assert second[1, 5, 25] == HEART  # still in the map: a dropped piece may be given it


def test_the_heart_is_filled_once_a_chamber_survives(predict):
    m = heart_map()
    m[0, 0, 20] = labels.id_of("left atrial appendage")
    predict.output[0:4, 2:20, 30:40] = 3  # left ventricle
    chambers = ready(HeartChambersAddOn)
    merged = sitk.GetArrayFromImage(chambers.run(image(m), image(m)))
    assert chambers.filled and not (merged == HEART).any()


def test_second_labels_have_no_plain_heart_once_the_chambers_ran():
    """The height check gives a dropped piece its second label: never the heart the chambers replaced."""
    m = heart_map()
    m[0, 0, 20] = CHAMBER["left ventricle"]
    chambers = HeartChambersAddOn()
    chambers.filled = True  # as after a merge that found chambers
    second = sitk.GetArrayFromImage(chambers.second_labels(image(m)))
    np.testing.assert_array_equal(second, np.where(np.isin(m, list(labels.family(HEART))), 0, m))
    np.testing.assert_array_equal(sitk.GetArrayFromImage(LiverAddOn().second_labels(image(m))), m)  # fills nothing


def test_second_labels_of_several_add_ons_in_one_pass_match_one_by_one():
    m = heart_map()
    m[0, 0, 20] = CHAMBER["left ventricle"]
    m[0, 1, 20] = labels.id_of("left atrial appendage")
    m[5, 5, 25] = labels.id_of("pulmonary vein")
    ran = [ready(KidneyAddOn), ready(LiverAddOn), ready(HeartChambersAddOn), ready(LungVesselsAddOn)]
    ran[2].filled = True  # as after a merge that found chambers
    one_by_one = image(m)
    for addon in ran:
        one_by_one = addon.hand_back(one_by_one)
        if addon.fills:
            arr = sitk.GetArrayFromImage(one_by_one)
            arr[arr == labels.id_of(addon.fills)] = 0
            one_by_one = sitk.GetImageFromArray(arr)
    np.testing.assert_array_equal(
        sitk.GetArrayFromImage(addons.second_labels(ran, image(m))), sitk.GetArrayFromImage(one_by_one)
    )


def test_heart_add_ons_after_the_chambers_find_the_heart_in_its_parts(predict):
    """The coronary arteries run on a heart that is all chambers, and the lung veins stay off the chambers."""
    m = heart_map()
    m[0:4, 0:20, 20:40] = CHAMBER["left ventricle"]
    assert CoronaryArteriesAddOn().main_organ_ml(image(m)) == pytest.approx(3.2)
    np.testing.assert_array_equal(
        ready(CoronaryArteriesAddOn).crop_mask(image(m)), np.isin(m, list(labels.family(HEART)))
    )
    predict.output[0, 0, 25] = 4  # lung veins over the ventricle
    merged = sitk.GetArrayFromImage(ready(LungVesselsAddOn).run(image(m), image(m)))
    assert merged[0, 0, 25] == CHAMBER["left ventricle"]


def test_a_part_goes_inside_its_organ_written_just_before(predict):
    """The lens: inside the eye the same add-on writes, never over a neighbour."""
    eye, lens = labels.id_of("left eye"), labels.id_of("left eye lens")
    m = base_map()
    m[0:10, 0:20, :] = labels.id_of("skull")
    m[12:14, 2:6, 30:34] = ID["spleen"]  # a neighbour: untouched
    predict.output[12:15, 0:5, 25:35] = 1  # left eye, partly over the spleen
    predict.output[13, 1:3, 26:28] = 3  # its lens
    merged = sitk.GetArrayFromImage(ready(HeadGlandsAddOn).run(image(m), image(m)))
    assert (merged[13, 1:3, 26:28] == lens).all() and merged[12, 0, 25] == eye
    assert (merged[12:14, 2:5, 30:34] == ID["spleen"]).all()


def test_the_airway_wall_writes_over_the_bronchi_not_the_trachea(predict):
    """The base trachea is its lumen and wall, as TotalSegmentator's reference outlines it; the bronchi aren't."""
    trachea, airway = labels.id_of("trachea"), labels.id_of("airway")
    m = heart_map()
    m[4:10, 0:4, 20:24] = trachea  # at the lung lobe's edge
    m[4:10, 4:8, 20:24] = airway
    predict.output[4:10, 0:8, 20:24] = 2  # the wall over both
    merged = sitk.GetArrayFromImage(ready(AirwayWallAddOn).run(image(m), image(m)))
    assert (merged[4:10, 0:4, 20:24] == trachea).all()
    assert (merged[4:10, 4:8, 20:24] == labels.id_of("airway wall")).all()


def test_add_ons_of_one_model_share_its_run_in_a_job(predict):
    m = base_map()
    m[0:10, 20:40, :] = labels.id_of("brain")
    predict.output[2, 25, 5] = 3  # venous sinuses
    predict.output[5, 30, 10] = 12  # frontal lobe
    ct = image(m)
    with sharing_runs():
        merged = ready(VenousSinusesAddOn).run(ct, image(m))
        merged = ready(BrainRegionsAddOn).run(ct, merged)
    assert len(predict.calls) == 1  # one model run for both
    result = sitk.GetArrayFromImage(merged)
    assert result[2, 25, 5] == labels.id_of("venous sinuses") and result[5, 30, 10] == labels.id_of("frontal lobe")
    ready(BrainRegionsAddOn).run(ct, image(m))
    assert len(predict.calls) == 2  # outside a job: run again


def test_the_brain_beyond_its_parts_goes_to_the_nearest_one(predict):
    """As the heart to its chambers: no plain "brain" is left between the parts to float in 3D; brain over 10 mm from
    every part goes."""
    brain, frontal, temporal = (labels.id_of(n) for n in ("brain", "frontal lobe", "temporal lobe"))
    value = {shared: value for value, shared in BrainRegionsAddOn.outputs.items()}
    m = base_map()
    m[0:10, 0:20, :] = brain  # in the liver's place: 16 mL
    predict.output[0:10, 0:20, 0:10] = value[frontal]
    predict.output[0:10, 0:20, 14:24] = value[temporal]
    regions = ready(BrainRegionsAddOn)
    merged = sitk.GetArrayFromImage(regions.run(image(m), image(m)))
    assert (merged[0:10, 0:20, 10:12] == frontal).all() and (merged[0:10, 0:20, 12:14] == temporal).all()
    assert (merged[0:10, 0:20, 24:34] == temporal).all()  # within 10 mm of it
    assert (merged[0:10, 0:20, 36:40] == 0).all()  # further: a stray scrap
    assert regions.filled and not (merged == brain).any()
    second = sitk.GetArrayFromImage(regions.second_labels(image(m)))
    assert not (second == brain).any()  # a dropped piece is never given the brain back


def test_the_brain_stays_when_its_parts_cover_little_of_it(predict, caplog):
    """A speck of brainstem found: the brain stays beside it, not turned into brainstem near it and dropped elsewhere."""
    brain, brainstem = labels.id_of("brain"), labels.id_of("brainstem")
    value = {shared: value for value, shared in BrainRegionsAddOn.outputs.items()}
    m = base_map()
    m[0:10, 0:20, :] = brain  # 8000 voxels
    predict.output[4:6, 8:10, 18:20] = value[brainstem]  # 8 of them
    regions = ready(BrainRegionsAddOn)
    merged = sitk.GetArrayFromImage(regions.run(image(m), image(m)))
    assert (merged[4:6, 8:10, 18:20] == brainstem).all() and (merged == brain).sum() == 8000 - 8
    assert not regions.filled and "cover 0% of the brain" in caplog.text
    assert (sitk.GetArrayFromImage(regions.second_labels(image(m))) == brain).any()  # the brain is still the brain


def test_structure_add_ons_share_their_model_with_the_vessel_add_on(fake_nnunet):
    """One model in memory per task, whichever add-on loads it."""
    assert ready(BrainRegionsAddOn).predictor(torch.device("cpu")) is ready(VenousSinusesAddOn).predictor(
        torch.device("cpu")
    )
    assert len(fake_nnunet.made) == 1


def test_ct_resampling_on_threads_is_totalsegmentators_bit_for_bit(monkeypatch):
    import nibabel as nib
    from totalsegmentator.resampling import change_spacing

    monkeypatch.setattr(addons, "RESAMPLE_THREADS", 3)
    rng = np.random.default_rng(0)
    data = rng.integers(-1024, 2000, (61, 47, 23)).astype(np.int32)
    affine = np.diag([0.7, 0.7, 2.5, 1.0])
    affine[:3, 3] = (10.0, -20.0, 30.0)
    ct = nib.Nifti1Image(data, affine)
    for spacing in ([1.5, 1.5, 1.5], [0.5, 0.9, 1.0]):
        ours = addons.resample_ct(ct, spacing)
        theirs = change_spacing(ct, spacing, order=1, dtype=np.int32, nr_cpus=1)
        np.testing.assert_array_equal(np.asarray(ours.dataobj), np.asarray(theirs.dataobj))
        np.testing.assert_array_equal(ours.affine, theirs.affine)
    exact = nib.Nifti1Image(data, np.diag([0.5, 0.5, 2.0, 1.0]))
    assert addons.resample_ct(exact, [0.5, 0.5, 2.0]) is exact  # already on the spacing, as change_spacing


def test_kept_pieces_is_without_specks_then_touching():
    rng = np.random.default_rng(1)
    mask = rng.random((20, 30, 30)) > 0.8
    region = np.zeros_like(mask)
    region[5:12, 5:20, 5:20] = True
    np.testing.assert_array_equal(
        addons.kept_pieces(mask, 4, region), addons.touching(addons.without_specks(mask, 4), region)
    )


def test_the_map_handed_back_in_boxes_matches_the_whole_map_handed_back():
    m = heart_map()
    m[0, 0, 20] = CHAMBER["left ventricle"]  # handed to the heart
    m[0, 1, 20] = labels.id_of("left atrial appendage")  # absorbed into the left atrium
    m[5, 5, 25] = labels.id_of("pulmonary vein")
    for addon in (ready(HeartChambersAddOn), ready(LungVesselsAddOn), ready(LiverAddOn)):
        np.testing.assert_array_equal(addon.handed_back(image(m)), sitk.GetArrayFromImage(addon.hand_back(image(m))))


def test_the_airway_wall_reuses_the_lung_vessels_reach_in_a_job_only():
    m = base_map()
    m[2:10, 20:40, :] = labels.id_of("right lung lower lobe")
    base = image(m)
    lungs, wall = ready(LungVesselsAddOn), ready(AirwayWallAddOn)
    with sharing_runs(base):
        near = lungs.near_main(base)
        assert wall.near_main(image(m)) is near
    assert wall.near_main(image(m)) is not near
    np.testing.assert_array_equal(wall.near_main(image(m)), near)
    with sharing_runs():  # no base map: each measured on its own map, none kept
        assert wall.near_main(image(m)) is not wall.near_main(image(m))


def test_a_reach_is_measured_on_the_base_map_whatever_ran_before():
    """The lung vessels carve the lobes: at 1 mm across, vessels moving the lung's edge from x = 19 to x = 17 would
    leave a wall piece at x = 34 17 mm away. Measured on the base map, the reach is the same as when the airway wall
    runs alone: the lungs as the base model found them."""
    m = base_map()
    m[2:10, 20:40, :20] = labels.id_of("right lung lower lobe")  # x 0-19
    base = image(m)
    carved = m.copy()
    carved[2:10, 20:40, 18:20] = labels.id_of("lung veins")  # the edge, now vessels: lobes end at x = 17
    lungs, wall = ready(LungVesselsAddOn), ready(AirwayWallAddOn)
    alone = wall.near_main(base)
    assert alone[5, 30, 34] and not wall.near_main(image(carved))[5, 30, 34]  # 15 mm from x = 19, 17 from x = 17
    with sharing_runs(base):
        lungs.near_main(base)
        np.testing.assert_array_equal(wall.near_main(image(carved)), alone)
    with sharing_runs(base):  # the wall first, on the carved map: the same
        np.testing.assert_array_equal(wall.near_main(image(carved)), alone)


@pytest.fixture
def threads(predict, monkeypatch):
    """`predict`, with each model call's thread recorded too, and several add-on models at once on the CPU."""
    import threading

    fake = TotalSegmentatorAddOn.segment_box

    def recorded(addon, ct, box, device):
        found = fake(addon, ct, box, device)
        predict.calls[-1]["thread"] = threading.current_thread().name
        return found

    monkeypatch.setattr(TotalSegmentatorAddOn, "segment_box", recorded)
    monkeypatch.setattr(addons, "ADDON_WORKERS", {"cpu": 3})
    return predict


def run_in_order(classes, m, ahead=True):
    """Each add-on run on the map the one before left, inside one job's `sharing_runs`, with their models run ahead
    or not; the merged map."""
    ct, merged = image(m), image(m)
    run = [ready(c) for c in classes]
    with sharing_runs(merged, ct, run if ahead else ()):
        for addon in run:
            merged = addon.run(ct, merged) or merged
    return sitk.GetArrayFromImage(merged)


def test_add_on_models_run_ahead_and_merge_as_one_at_a_time(threads):
    m = heart_map()
    threads.output[10:12, 20:22, 0:2] = 2  # a kidney cyst; to the liver add-on, nothing it keeps
    threads.output[0:2, 0:4, 20:24] = 1  # in the heart: a chamber
    threads.output[2:4, 2:6, 0:4] = 1  # in the liver: a vessel
    classes = (KidneyAddOn, LiverAddOn, HeartChambersAddOn)
    one_at_a_time = run_in_order(classes, m, ahead=False)
    assert {c["thread"] for c in threads.calls} == {"MainThread"}
    threads.calls.clear()
    ahead = run_in_order(classes, m)
    assert len(threads.calls) == 3 and all(c["thread"].startswith("add-on") for c in threads.calls)
    assert np.array_equal(ahead, one_at_a_time)
    assert (ahead[2:4, 2:6, 0:4] == VESSEL).all()  # something was merged


def test_add_ons_run_ahead_share_one_run_of_their_model(threads):
    m = base_map()
    m[0:10, 20:40, :] = labels.id_of("brain")
    threads.output[2, 25, 5] = 3  # venous sinuses
    threads.output[5, 30, 10] = 12  # frontal lobe
    result = run_in_order((KidneyAddOn, VenousSinusesAddOn, BrainRegionsAddOn), m)
    assert len(threads.calls) == 2  # the kidney's model, and one for both
    assert result[2, 25, 5] == labels.id_of("venous sinuses") and result[5, 30, 10] == labels.id_of("frontal lobe")


def test_an_add_on_without_its_organ_is_not_run_ahead(threads):
    m = base_map()  # no heart
    run_in_order((KidneyAddOn, HeartChambersAddOn, LiverAddOn), m)
    assert sorted(type(c["addon"]).__name__ for c in threads.calls) == ["KidneyAddOn", "LiverAddOn"]


def test_a_model_failing_ahead_fails_its_own_add_on_only(threads, monkeypatch):
    fake = TotalSegmentatorAddOn.segment_box

    def failing(addon, ct, box, device):
        if addon.name == "kidney":
            raise RuntimeError("broken model")
        return fake(addon, ct, box, device)

    monkeypatch.setattr(TotalSegmentatorAddOn, "segment_box", failing)
    threads.output[2:4, 2:6, 0:4] = 1  # in the liver: a vessel
    ct, merged = image(base_map()), image(base_map())
    kidney, liver = ready(KidneyAddOn), ready(LiverAddOn)
    with sharing_runs(merged, ct, [kidney, liver]):
        with pytest.raises(RuntimeError, match="broken model"):
            kidney.run(ct, merged)
        merged = liver.run(ct, merged)
    assert (sitk.GetArrayFromImage(merged)[2:4, 2:6, 0:4] == VESSEL).all()


def test_a_passed_add_ons_run_is_let_go(threads):
    ct, base = image(base_map()), image(base_map())
    kidney, liver = ready(KidneyAddOn), ready(LiverAddOn)
    with sharing_runs(base, ct, [kidney, liver]):
        liver.run(ct, base)  # the kidney add-on passed over (as when it isn't asked for after all)
        assert not addons._AHEAD.running
    assert addons._AHEAD is None


def test_add_on_models_run_one_at_a_time_where_not_measured(predict, monkeypatch):
    """The CPU (and MPS) run them in turn, in the job's own thread, as before."""
    import threading

    names = []
    fake = TotalSegmentatorAddOn.segment_box

    def recorded(addon, ct, box, device):
        names.append(threading.current_thread().name)
        return fake(addon, ct, box, device)

    monkeypatch.setattr(TotalSegmentatorAddOn, "segment_box", recorded)
    run_in_order((KidneyAddOn, LiverAddOn), base_map())
    assert names == ["MainThread", "MainThread"]


def test_an_add_on_run_ahead_reports_its_models_seconds_and_its_wait(threads):
    m = heart_map()
    ct, merged = image(m), image(m)
    kidney, liver = ready(KidneyAddOn), ready(LiverAddOn)
    with sharing_runs(merged, ct, [kidney, liver]):
        kidney.run(ct, merged)
        model, waited = addons.ran_ahead(kidney.task)
        assert model >= 0 and waited >= 0
        assert addons.ran_ahead(liver.task) is None  # not reached yet
    assert addons.ran_ahead(kidney.task) is None  # after the job


def test_an_add_on_reached_before_its_run_started_is_not_run_ahead_later(monkeypatch):
    import threading

    gate = threading.Event()

    class Fake:
        device = SimpleNamespace(type="cpu")

        def __init__(self, task):
            self.task, self.calls = task, 0

        def main_organ_ml(self, _base):
            return 100.0

        def _predict_once(self, _ct, _base):
            self.calls += 1
            gate.wait(5)  # the first runs keep both workers busy
            return self.task

    monkeypatch.setattr(addons, "ADDON_WORKERS", {"cpu": 2})  # 2 at once, 4 started ahead at most
    fakes = [Fake(task) for task in "abcdef"]
    ahead = addons._Ahead(object(), object(), fakes)
    assert set(ahead.running) == set("abcd") and [f.task for f in ahead.waiting] == ["e", "f"]

    assert ahead.take("f") is None  # reached before its run started (a to e passed): the job runs it now
    assert ahead.waiting == [] and ahead.running == {}
    gate.set()
    ahead.close()
    assert [f.calls for f in fakes] == [1, 1, 0, 0, 0, 0]  # the two already going finish; nothing else starts


def test_a_failure_setting_up_runs_ahead_leaves_the_add_ons_to_run_one_at_a_time(predict, monkeypatch, caplog):
    def broken(*_args):
        raise RuntimeError("no volumes")

    monkeypatch.setattr(addons, "ADDON_WORKERS", {"cpu": 3})
    monkeypatch.setattr(addons.TotalSegmentatorAddOn, "main_organ_ml", broken, raising=True)
    m = heart_map()
    ct, merged = image(m), image(m)
    kidney = ready(KidneyAddOn)
    with sharing_runs(merged, ct, [kidney, ready(LiverAddOn)]):
        assert addons._AHEAD is None
    assert "one at a time" in caplog.text


def test_the_pipeline_records_what_an_add_on_run_ahead_takes_alone(threads):
    from holo.jobs import pipeline, store
    from holo.timing import StageTimer

    m = heart_map()
    kidney, liver = ready(KidneyAddOn), ready(LiverAddOn)
    job = SimpleNamespace(id="job", ct=image(m), addons=("kidney", "liver"))
    loaded = SimpleNamespace(addons={"kidney": kidney, "liver": liver})
    timer, outcome = StageTimer(), store.AddonOutcome()

    pipeline._run_addons(job, loaded, image(m), timer, outcome)

    stages = timer.report()["stages"]
    assert outcome.failed == {}
    assert all("alone_seconds" in stages[f"add-on {name}"] for name in ("kidney", "liver"))
