import dataclasses
import os
import sys
from pathlib import Path
from types import SimpleNamespace

import nibabel as nib
import numpy as np
import psutil
import pytest
import SimpleITK as sitk
import torch
import totalsegmentator.nnunet

from holo import devices
from holo.ct_input import ras_affine
from holo.models import SegmentationModel
from holo.processing.texturing import Tissue, tissue_of
from holo.segmentation import addons, labels
from holo.segmentation.addons import (
    ADDONS,
    VESSELS,
    AbdominalArteriesAddOn,
    CoronaryArteriesAddOn,
    KidneyAddOn,
    LiverAddOn,
    LungVesselsAddOn,
    PulmonaryArteryAddOn,
    from_nifti,
    to_nifti,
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
    """TotalSegmentator's predict call replaced: returns `predict.output` on the CT's grid and records each call."""
    state = SimpleNamespace(calls=[], fail_on_gpu=False, fail_on_cpu=False, output=np.zeros((20, 40, 40), np.uint8))

    def fake(file_in, file_out, task_id, **kwargs):
        state.calls.append({"ct": file_in, "task_id": task_id, "handling": sys.exc_info()[1], **kwargs})
        if state.fail_on_gpu and isinstance(kwargs["device"], torch.device):
            raise RuntimeError("out of memory")
        if state.fail_on_cpu and kwargs["device"] == "cpu":
            raise RuntimeError("broken scan")
        return nib.Nifti1Image(state.output.transpose(2, 1, 0), file_in.affine), None, None

    monkeypatch.setattr(totalsegmentator.nnunet, "nnUNet_predict_image", fake)
    return state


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


def test_crop_mask_is_exactly_the_crop_organs():
    m = base_map()
    mask = ready(KidneyAddOn).crop_mask(image(m))
    assert mask.dtype == np.uint8
    np.testing.assert_array_equal(mask, np.isin(m, list(KidneyAddOn.crop_ids)))
    assert not mask[m == ID["aorta"]].any() and not mask[m == LEFT_CYST].any()


def test_crop_mask_leaves_out_stray_scraps_but_keeps_real_pieces():
    """A scrap of liver far away would stretch the crop over the whole scan; a colon in two big pieces keeps both."""
    m = base_map()
    m[10:, 35:, 18:22] = 0  # the colon cut in two (180 and 162 voxels)
    m[19, 39, 39] = ID["liver"]  # one stray voxel of liver
    mask = ready(KidneyAddOn).crop_mask(image(m))
    assert mask[m == ID["colon"]].all() and mask[m == ID["spleen"]].all()
    assert not mask[19, 39, 39] and mask[m == ID["liver"]].sum() == (m == ID["liver"]).sum() - 1


def test_lps_ras_round_trip():
    """Different values in every voxel, oblique and anisotropic: same voxel, same world position, back unchanged."""
    array = np.arange(6 * 5 * 4, dtype=np.int16).reshape(6, 5, 4)
    ct = image(array)
    nifti = to_nifti(ct)
    assert nifti.affine is not None
    for i, j, k in [(0, 0, 0), (3, 1, 4), (2, 4, 5)]:
        assert nifti.dataobj[i, j, k] == array[k, j, i]
        lps = np.array(ct.TransformIndexToPhysicalPoint((i, j, k)))
        np.testing.assert_allclose((nifti.affine @ [i, j, k, 1])[:3], lps * [-1, -1, 1])
    back = from_nifti(nifti, ct)
    np.testing.assert_array_equal(sitk.GetArrayFromImage(back), array)
    assert (back.GetOrigin(), back.GetSpacing(), back.GetDirection()) == (
        ct.GetOrigin(),
        ct.GetSpacing(),
        ct.GetDirection(),
    )
    mask = to_nifti((array > 50).astype(np.uint8), ct)  # an array on the CT's grid
    np.testing.assert_array_equal(mask.affine, ras_affine(ct))
    with pytest.raises(ValueError, match="grid"):
        from_nifti(nib.Nifti1Image(np.zeros((4, 5, 6), np.uint8), np.eye(4)), ct)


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


def test_predict_gets_the_task_settings(predict):
    m = base_map()
    ct = image(m.astype(np.int16))
    ready(KidneyAddOn).run(ct, image(m))
    (call,) = predict.calls
    assert (call["task_id"], call["trainer"], call["resample"], call["crop_addon"]) == (
        789, "nnUNetTrainer_DASegOrd0_NoMirroring", [1.5] * 3, [10] * 3
    )  # fmt: skip
    assert (call["task_name"], call["model"], call["folds"], call["plans"]) == (
        "kidney_cysts",
        "3d_fullres",
        [0],
        "nnUNetPlans",
    )
    assert (call["nr_threads_resampling"], call["nr_threads_saving"], call["device"]) == (1, 1, "cpu")
    np.testing.assert_array_equal(call["crop"].dataobj, ready(KidneyAddOn).crop_mask(image(m)).transpose(2, 1, 0))
    np.testing.assert_array_equal(call["crop"].affine, call["ct"].affine)


def test_gpu_failure_retried_once_on_the_cpu(predict):
    predict.fail_on_gpu = True
    predict.output[2, 5, 5] = 1
    merged = ready(LiverAddOn, GPU).run(image(base_map()), image(base_map()))
    assert merged is not None
    assert [c["device"] for c in predict.calls] == [torch.device("cuda"), "cpu"]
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


def test_vessel_addons_write_only_vessels():
    for name in VESSELS:
        written = {labels.name_of(i) for i in ADDONS[name].outputs.values()}
        assert written and all(tissue_of(n) in (Tissue.artery, Tissue.vein) for n in written), name
    assert LungVesselsAddOn.outputs == {3: labels.id_of("lung arteries"), 4: labels.id_of("lung veins")}  # no airways


def test_lung_vessels_merge_leaves_the_base_airway(predict):
    m = base_map()
    m[0, 0, 0] = labels.id_of("airway")
    predict.output[0, 0, 0] = 1  # its own airway: not kept
    predict.output[5, 5, 5] = 3  # lung arteries
    predict.output[5, 5, 6] = 4  # lung veins
    m[:2, 20:30, :10] = labels.id_of("left lung upper lobe")  # 200 voxels: under 2 mL
    m[2:10, 20:40, :] = labels.id_of("right lung lower lobe")  # 6400 voxels
    merged = sitk.GetArrayViewFromImage(ready(LungVesselsAddOn).run(image(m), image(m)))
    assert merged[0, 0, 0] == labels.id_of("airway")
    assert (merged[5, 5, 5], merged[5, 5, 6]) == (labels.id_of("lung arteries"), labels.id_of("lung veins"))


def test_heart_side_addons_never_write_over_the_heart(predict):
    heart, pv, veins = labels.id_of("heart"), labels.id_of("pulmonary vein"), labels.id_of("lung veins")
    m = base_map()
    m[2:10, 20:40, :] = labels.id_of("right lung lower lobe")  # 6400 voxels: enough to run
    m[0:4, 0:20, 0:20] = heart  # 1600 voxels: 3.2 mL, enough for the heart add-ons to run
    m[0, 30, 30] = pv
    predict.output[0, 0:2, 0:2] = 4  # lung veins over the heart (its left atrium): stays heart
    predict.output[3, 25, 0] = 4  # in the lung: written
    merged = sitk.GetArrayViewFromImage(ready(LungVesselsAddOn).run(image(m), image(m)))
    assert (merged[0, 0:2, 0:2] == heart).all() and merged[3, 25, 0] == veins
    assert merged[0, 30, 30] == veins  # the base pulmonary vein becomes lung veins
    assert np.asarray(sitk.GetArrayViewFromImage(LungVesselsAddOn().hand_back(image(m))))[0, 30, 30] == veins

    predict.output[...] = 0
    predict.output[0, 0:2, 0:2] = 1  # heartchambers_highres's pulmonary artery... over the heart: stays heart
    predict.output[5, 10, 10] = 1  # outside it (here liver: written)
    pa = PulmonaryArteryAddOn
    value = next(v for v, i in pa.outputs.items() if i == labels.id_of("pulmonary artery"))
    predict.output[predict.output == 1] = value
    merged = sitk.GetArrayViewFromImage(ready(pa).run(image(m), image(m)))
    assert (merged[0, 0:2, 0:2] == heart).all() and merged[5, 10, 10] == labels.id_of("pulmonary artery")


def test_addon_without_crop_organs_runs_on_the_whole_scan(predict):
    assert AbdominalArteriesAddOn.crop_ids == frozenset()
    ready(AbdominalArteriesAddOn).run(image(base_map()), image(base_map()))  # the kidneys make it run
    (call,) = predict.calls
    assert call["crop"] is None and call["task_name"] == "renal_arteries"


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
