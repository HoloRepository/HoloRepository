"""NV-Segment-CT engine without the real model: preprocessing, window plan, streaming and mapping back.

Streaming and mapping run with a small window and 5 channels (patched: 4 classes and the airway), so MONAI's whole-volume
references stay tiny.
"""

import dataclasses
from itertools import pairwise
from typing import cast

import numpy as np
import pytest
import SimpleITK as sitk
import torch
import torch.nn.functional as F
from monai.data.meta_tensor import MetaTensor
from monai.data.utils import dense_patch_slices
from monai.inferers.utils import _get_scan_interval, sliding_window_inference
from monai.networks.nets.vista3d import VISTA3D
from monai.transforms.compose import Compose
from monai.transforms.io.array import LoadImage

from holo import devices
from holo.models import SegmentationModel
from holo.segmentation import labels as label_list
from holo.segmentation.engines.nv_segment_ct import NVSegmentCT, inference, mapping
from holo.segmentation.engines.nv_segment_ct.inference import (
    Slab,
    buffer_device,
    pad,
    plan_rows,
    stream,
    windows_per_pass,
)
from holo.segmentation.engines.nv_segment_ct.mapping import LabelMap, choose
from holo.segmentation.engines.nv_segment_ct.model import AIRWAY, CHANNELS, EVERYTHING
from holo.segmentation.engines.nv_segment_ct.preprocess import (
    CROP_SCALE_ORIENT,
    RESAMPLE_WITH_MONAI,
    NoBodyError,
    Prepared,
    preprocess,
    resample_on_device,
    to_tensor,
)
from holo.timing import StageTimer

CPU = devices.setup("cpu")
TILTED = (np.array(sitk.VersorTransform((0.1, 0.2, 1.0), 0.3).GetMatrix()).reshape(3, 3) @ np.diag([1, -1, 1])).ravel()
AXIAL = np.eye(3).ravel()


def make_ct(direction=TILTED, radii=(40, 30, 25), size=(100, 90, 60), spacing=(0.8, 0.8, 2.5)) -> sitk.Image:
    """An ellipsoid "body" at 40 HU in air, centred, on the given grid."""
    z, y, x = np.mgrid[: size[2], : size[1], : size[0]]
    centre = [n / 2 for n in size]
    body = sum(((axis - c) / r) ** 2 for axis, c, r in zip((x, y, z), centre, radii, strict=True)) < 1
    ct = sitk.GetImageFromArray(np.where(body, 40, -1000).astype(np.int16))
    ct.SetSpacing(spacing)
    ct.SetOrigin((-40.0, -36.0, 100.0))
    ct.SetDirection(tuple(float(v) for v in direction))
    return ct


def body_mask(ct: sitk.Image) -> np.ndarray:
    return sitk.GetArrayFromImage(ct) > 0  # [Z, Y, X]


# ---------------------------------------------------------------- preprocessing


@pytest.mark.parametrize("direction", [AXIAL, TILTED])
def test_to_tensor_matches_load_image(tmp_path, direction):
    ct = make_ct(direction)
    sitk.WriteImage(ct, tmp_path / "ct.nii")
    ours, monai = to_tensor(ct), LoadImage(image_only=True, ensure_channel_first=True)(tmp_path / "ct.nii")
    assert isinstance(monai, MetaTensor)
    assert torch.equal(ours.as_tensor(), monai.as_tensor().float())
    assert torch.allclose(ours.affine, monai.affine.double(), atol=1e-6)  # NIfTI stores geometry as float32


@pytest.mark.parametrize(
    ("direction", "spacing"), [(AXIAL, (0.7, 0.8, 2.5)), (TILTED, (0.9, 1.1, 2.0)), (AXIAL, (1.5, 1.5, 1.5))]
)
def test_resampling_matches_spacing(direction, spacing):
    image = to_tensor(make_ct(direction, spacing=spacing))
    ours, monai = resample_on_device(image, CPU), RESAMPLE_WITH_MONAI(image)
    assert isinstance(monai, MetaTensor)
    assert ours.shape == monai.shape
    assert torch.allclose(ours.affine, monai.affine)
    assert torch.allclose(ours.as_tensor(), monai.as_tensor(), atol=0.05)  # HU, float32 vs MONAI's float64


@pytest.mark.parametrize("grid_sample", [True, False])
def test_preprocess_matches_release_chain(tmp_path, grid_sample):
    """Axis-aligned scans match exactly (oblique ones may pick a grid up to a voxel apart)."""
    ct = make_ct(AXIAL)
    sitk.WriteImage(ct, tmp_path / "ct.nii")
    release = Compose([LoadImage(image_only=True, ensure_channel_first=True), RESAMPLE_WITH_MONAI, CROP_SCALE_ORIENT])
    expected = release(tmp_path / "ct.nii")
    assert isinstance(expected, MetaTensor)
    prepared = preprocess(ct, dataclasses.replace(CPU, grid_sample=grid_sample))
    assert prepared.image.shape == (1, *expected.shape)
    assert torch.allclose(prepared.image[0], expected.as_tensor(), atol=1e-4)
    assert torch.allclose(prepared.affine, expected.affine.double(), atol=1e-6)


def test_scan_without_body_raises():
    with pytest.raises(NoBodyError):
        preprocess(make_ct(radii=(0.1, 0.1, 0.1)), CPU)


# ---------------------------------------------------------------- window plan


@pytest.mark.parametrize("shape", [(100, 130, 61), (128, 128, 128), (127, 300, 1), (200, 140, 300), (377, 377, 734)])
def test_window_plan_matches_monai(shape):
    image = torch.rand(1, 1, *shape)
    padded, padding = pad(image)
    diff = [max(128 - n, 0) for n in shape]
    expected = F.pad(image, [a for d in reversed(diff) for a in (d // 2, d - d // 2)], mode="replicate")  # MONAI's
    assert torch.equal(padded, expected)
    assert all(before + after == d for (before, after), d in zip(padding, diff, strict=True))

    x, y, z = padded.shape[2:]
    size = (x, y, z)
    monai = dense_patch_slices(size, (128,) * 3, _get_scan_interval(size, (128,) * 3, 3, (0.25,) * 3))
    rows = plan_rows(size)
    assert [r.z_start for r in rows] == sorted({int(w[2].start) for w in monai})
    assert all(w[2].start == r.z_start for r in rows for w in r.windows)
    flat = [tuple((s.start, s.stop) for s in w) for r in rows for w in r.windows]
    assert sorted(flat) == sorted(tuple((int(s.start), int(s.stop)) for s in w) for w in monai)


@pytest.mark.parametrize(
    ("free", "window", "expected"), [(None, None, 1), (7, 4.3, 1), (11.8, 4.3, 2), (30, 4.3, 4), (0.5, 4.3, 1)]
)
def test_windows_per_pass(free, window, expected):
    assert windows_per_pass(free, window) == expected


@pytest.mark.parametrize(("kind", "expected"), [("cuda", 1), ("mps", 4), ("xpu", 4)])
def test_one_window_per_pass_on_cuda_whatever_the_free_memory(kind, expected):
    class FreeDevice:
        type = kind

        def free_gb(self):
            return 40.0

    assert inference.per_pass(FreeDevice(), window_gb=1.6) == expected


# ---------------------------------------------------------------- streaming and mapping (small window, 5 channels)

SMALL = 16
CLASSES = EVERYTHING[:4]
SMALL_CHANNELS = (*CLASSES, AIRWAY)


@pytest.fixture
def small(monkeypatch):
    monkeypatch.setattr(inference, "WINDOW", SMALL)
    monkeypatch.setattr(inference, "CHANNELS", SMALL_CHANNELS)
    monkeypatch.setattr(mapping, "EVERYTHING", CLASSES)


class Fake(torch.nn.Module):
    """5 channels from the voxel values and each window's position, so a misplaced window changes the result."""

    def forward(self, x, patch_coords, class_vector=None, transpose=True):
        k = torch.arange(1, len(SMALL_CHANNELS) + 1, dtype=x.dtype, device=x.device).view(1, -1, 1, 1, 1)
        where = [c[4].start + 3 * c[3].start + 7 * c[2].start for c in patch_coords]
        where = torch.tensor(where, dtype=x.dtype, device=x.device)
        return torch.sin(x * 7 + k) + k * x + where.view(-1, 1, 1, 1, 1) / 1000


@pytest.mark.parametrize("shape", [(10, 20, 50), (16, 16, 16), (33, 17, 45)])
@pytest.mark.parametrize("per_pass", [1, 4])
def test_streaming_equals_whole_volume(small, monkeypatch, shape, per_pass):
    monkeypatch.setattr(inference, "windows_per_pass", lambda *_: per_pass)
    image = torch.rand(1, 1, *shape)
    padded, padding = pad(image)
    x, y, z = padded.shape[2:]
    rows = plan_rows((x, y, z))
    slabs = list(stream(cast(VISTA3D, Fake()), padded, padding, rows, CPU, None, StageTimer()))

    assert slabs[0].z.start == 0 and slabs[-1].z.stop == shape[2]
    assert all(a.z.stop == b.z.start for a, b in pairwise(slabs))  # contiguous, no gaps
    ours = torch.cat([s.scores for s in slabs], dim=-1)
    whole = sliding_window_inference(
        image, SMALL, 4, lambda x, patch_coords: Fake()(x, patch_coords),
        overlap=0.25, mode="constant", padding_mode="replicate", with_coord=True,
    )[0]  # fmt: skip
    assert torch.allclose(ours, whole, atol=1e-5)
    assert all(torch.equal(a, b) for a, b in zip(choose(ours), choose(whole), strict=True))


def test_stream_reports_progress_after_each_row_but_the_last(small, monkeypatch):
    """Once the device has run them (after each row's sync: the device queues work ahead); the caller reports the end."""
    monkeypatch.setattr(inference, "windows_per_pass", lambda *_: 2)
    synced = []
    monkeypatch.setattr(devices.Device, "sync", lambda self: synced.append(len(reported)))
    padded, padding = pad(torch.rand(1, 1, 33, 17, 45))
    x, y, z = padded.shape[2:]
    rows = plan_rows((x, y, z))
    reported: list[tuple[int, int]] = []
    slabs = stream(cast(VISTA3D, Fake()), padded, padding, rows, CPU, None, StageTimer(), lambda *a: reported.append(a))
    list(slabs)

    total = sum(len(row.windows) for row in rows)
    assert len(rows) > 2
    assert reported == [(0, total)] + [(int(done), total) for done in np.cumsum([len(r.windows) for r in rows])[:-1]]
    assert synced[: len(rows) - 1] == list(range(1, len(rows)))  # each report after its row's sync


def test_setting_up_inference_is_timed_as_preprocessing(small):
    """Emptying the cache and placing the buffers: timed, so the ETA learns that time with the rest of preparing."""
    timer = StageTimer()
    padded, padding = pad(torch.rand(1, 1, 10, 20, 30))
    x, y, z = padded.shape[2:]
    list(stream(cast(VISTA3D, Fake()), padded, padding, plan_rows((x, y, z)), CPU, None, timer))
    assert set(timer.report()["stages"]) == {"preprocessing", "inference"}


def test_segment_reports_the_end_after_the_last_mapping_back(small, monkeypatch):
    engine = NVSegmentCT()
    engine.device, engine.model = CPU, cast(VISTA3D, Fake())
    events: list[object] = []
    image = LabelMap.image
    monkeypatch.setattr(LabelMap, "image", lambda self, *a: events.append("mapped") or image(self, *a))
    result = engine.segment(make_ct(AXIAL, size=(40, 36, 30)), StageTimer(), lambda *a: events.append(a))

    done, total = events[-1]  # type: ignore[misc]
    assert done == total > 0 and events[-2] == "mapped"
    assert events[0] == (0, total)
    assert result.second is not None and result.second.GetSize() == result.labels.GetSize()
    assert result.model_grid is not None and result.model_grid_second is not None
    assert result.model_grid_second.GetSize() == result.model_grid.GetSize()


@pytest.mark.parametrize(
    ("size", "spacing", "direction"),
    [
        ((200, 200, 100), (1.0, 1.0, 3.0), AXIAL),
        # 481 x 0.7 / 1.5 = 224.5 → 224, but the grid has 225 (MONAI's (n - 1) x spacing / 1.5 + 1): one more window
        ((481, 150, 60), (0.7, 0.8, 2.5), AXIAL),
        ((300, 281, 143), (0.7, 0.77, 1.25), AXIAL),
        ((240, 220, 120), (0.9, 0.9, 1.5), TILTED),  # oblique: the grid covers the rotated corners
    ],
)
def test_work_is_the_windows_inference_runs_when_nothing_is_cropped(size, spacing, direction):
    """A scan full of body: the crop keeps it all, so Engine.work counts exactly the windows inference plans."""
    ct = sitk.Image(*size, sitk.sitkInt16) + 40
    ct.SetSpacing(spacing)
    ct.SetDirection(tuple(float(v) for v in direction))
    padded, _ = pad(preprocess(ct, CPU).image)
    x, y, z = padded.shape[2:]
    assert NVSegmentCT().work(ct) == sum(len(row.windows) for row in plan_rows((x, y, z))) > 1


class Tight(Fake):
    """Runs out of memory on any pass of more than `fits` windows; records each pass's size."""

    def __init__(self, fits):
        super().__init__()
        self.fits, self.passes = fits, []

    def forward(self, x, patch_coords, class_vector=None, transpose=True):
        self.passes.append(len(x))
        if len(x) > self.fits:
            raise torch.OutOfMemoryError("XPU out of memory. Tried to allocate 768.00 MiB.")
        return super().forward(x, patch_coords, class_vector, transpose)


def test_out_of_memory_runs_fewer_windows_per_pass(small, monkeypatch):
    """The driver's free memory can promise more than it gives (Intel Arc): the same windows run again, fewer at a
    time, with the same result, and the smaller pass is kept for the rest of the job."""
    monkeypatch.setattr(inference, "windows_per_pass", lambda *_: 4)
    image = torch.rand(1, 1, 33, 17, 45)
    padded, padding = pad(image)
    rows = plan_rows(tuple(padded.shape[2:]))
    model = Tight(fits=1)
    slabs = list(stream(cast(VISTA3D, model), padded, padding, rows, CPU, None, StageTimer()))

    expected = list(stream(cast(VISTA3D, Fake()), padded, padding, rows, CPU, None, StageTimer()))
    assert torch.allclose(torch.cat([s.scores for s in slabs], -1), torch.cat([s.scores for s in expected], -1))
    assert model.passes[:3] == [4, 2, 1] and set(model.passes[3:]) == {1}


def test_out_of_memory_halves_rounding_up(small, monkeypatch):
    """3 windows that don't fit become 2, not 1: the job runs no slower than it has to."""
    monkeypatch.setattr(inference, "windows_per_pass", lambda *_: 3)
    padded, padding = pad(torch.rand(1, 1, 33, 17, 45))
    rows = plan_rows(tuple(padded.shape[2:]))
    model = Tight(fits=2)
    list(stream(cast(VISTA3D, model), padded, padding, rows, CPU, None, StageTimer()))
    assert model.passes[:2] == [3, 2] and max(model.passes[1:]) == 2


def test_out_of_memory_on_one_window_fails_the_job(small, monkeypatch):
    monkeypatch.setattr(inference, "windows_per_pass", lambda *_: 2)
    padded, padding = pad(torch.rand(1, 1, 33, 17, 45))
    rows = plan_rows(tuple(padded.shape[2:]))
    with pytest.raises(torch.OutOfMemoryError):
        list(stream(cast(VISTA3D, Tight(fits=0)), padded, padding, rows, CPU, None, StageTimer()))


def test_cache_emptied_before_planning(small, monkeypatch):
    """The plan reads the driver's free memory, which counts PyTorch's cache as used: the cache goes first."""
    order = []
    monkeypatch.setattr(devices, "empty_cache_on", lambda device: order.append("empty cache"))
    place = inference.buffer_device
    monkeypatch.setattr(inference, "buffer_device", lambda *args: order.append("place buffer") or place(*args))
    monkeypatch.setattr(inference, "windows_per_pass", lambda *_: order.append("windows per pass") or 1)
    padded, padding = pad(torch.rand(1, 1, 10, 20, 30))
    rows = plan_rows(tuple(padded.shape[2:]))
    list(stream(cast(VISTA3D, Fake()), padded, padding, rows, CPU, None, StageTimer()))
    assert order == ["empty cache", "place buffer", "windows per pass"]


def test_scan_carries_on_when_emptying_the_cache_fails(small, monkeypatch):
    def broken(device):
        raise RuntimeError("driver error")

    monkeypatch.setattr(devices, "empty_cache_on", broken)
    image = torch.rand(1, 1, 10, 20, 30)
    padded, padding = pad(image)
    slabs = list(
        stream(cast(VISTA3D, Fake()), padded, padding, plan_rows(tuple(padded.shape[2:])), CPU, None, StageTimer())
    )
    assert torch.cat([s.scores for s in slabs], dim=-1).shape[-1] == image.shape[-1]


@pytest.mark.parametrize(
    ("free", "buffer", "window", "expected"),
    [(None, 5.0, 3.0, "gpu"), (20.0, 5.0, 3.0, "gpu"), (7.0, 5.0, 3.0, "cpu"), (7.0, 5.0, None, "gpu")],
)
def test_buffer_goes_to_ram_only_when_it_does_not_fit(monkeypatch, free, buffer, window, expected):
    monkeypatch.setattr(inference, "_free_ram_gb", lambda where: 64.0)
    gpu = dataclasses.replace(CPU, device=torch.device("meta"))  # stands in for a GPU
    object.__setattr__(gpu, "free_gb", lambda: free)
    assert buffer_device(buffer, gpu, window).type == {"gpu": "meta", "cpu": "cpu"}[expected]


@pytest.mark.parametrize("on_gpu", [True, False])  # GPU falling back to RAM; the CPU itself
def test_buffer_too_big_for_ram_raises(monkeypatch, on_gpu):
    monkeypatch.setattr(inference, "_free_ram_gb", lambda where: 6.0)
    device = dataclasses.replace(CPU, device=torch.device("meta") if on_gpu else CPU.device)  # a copy: CPU is shared
    object.__setattr__(device, "free_gb", lambda: 4.0 if on_gpu else None)
    with pytest.raises(inference.ScanTooWideError, match="too wide for this machine: it needs 8.0 GB"):
        buffer_device(8.0, device, 1.0)
    assert buffer_device(4.9, device, 1.0).type == "cpu"  # fits in the RAM that is free


@pytest.mark.skipif(not torch.backends.mps.is_available() and not torch.cuda.is_available(), reason="needs a GPU")
def test_buffer_in_ram_gives_the_same_scores(small, monkeypatch):
    gpu = devices.setup()
    image = torch.rand(1, 1, 20, 30, 50, device=gpu.device)
    padded, padding = pad(image)
    x, y, z = padded.shape[2:]
    rows = plan_rows((x, y, z))

    def run():
        return torch.cat(
            [s.scores for s in stream(cast(VISTA3D, Fake()), padded, padding, rows, gpu, None, StageTimer())], dim=-1
        ).cpu()

    on_gpu = run()
    monkeypatch.setattr(inference, "buffer_device", lambda *_: torch.device("cpu"))
    assert torch.allclose(run(), on_gpu, atol=1e-6)


def test_label_rule():
    scores = torch.full((len(CHANNELS), 4), -1.0)
    scores[:3, 1] = torch.tensor([0.1, 0.5, 0.2])  # best: channel 1
    scores[:2, 2] = 0.3  # tie: argmax keeps the first
    scores[:, 3] = 0.0  # all ≤ 0: background
    labels, _ = choose(scores)
    assert labels.tolist() == [0, EVERYTHING[1], EVERYTHING[0], 0]


def test_second_label_is_the_next_best_channel_scored_above_0():
    scores = torch.full((len(CHANNELS), 4), -1.0)
    scores[:3, 0] = torch.tensor([0.1, 0.5, 0.2])  # second: channel 2
    scores[:2, 1] = 0.3  # tie: the other of the two
    scores[:2, 2] = torch.tensor([0.4, -0.1])  # the next best ≤ 0: none
    before = scores.clone()
    labels, second = choose(scores)
    assert second.tolist() == [EVERYTHING[2], EVERYTHING[1], 0, 0]
    assert labels.tolist() == [EVERYTHING[1], EVERYTHING[0], EVERYTHING[0], 0]
    assert torch.equal(scores, before)  # put back as it was


LUNG = EVERYTHING.index(label_list.id_of("left lung upper lobe"))


@pytest.mark.parametrize(
    ("best", "airway", "expected"),
    [(None, 0.2, AIRWAY), (LUNG, 0.2, AIRWAY), (0, 0.2, EVERYTHING[0]), (LUNG, 0.0, EVERYTHING[LUNG]), (None, -1, 0)],
)  # over background or lung only, where its score is > 0
def test_the_airway_is_laid_over_background_and_lung(best, airway, expected):
    scores = torch.full((len(CHANNELS), 1), -1.0)
    if best is not None:
        scores[best] = 2.0  # far above the airway's score: it isn't chosen among the others
    scores[-1] = airway
    assert choose(scores)[0].item() == expected


def test_where_the_airway_is_laid_the_second_label_is_what_it_displaced():
    scores = torch.full((len(CHANNELS), 3), -1.0)
    scores[LUNG, 0], scores[0, 0] = 2.0, 1.0  # over a lobe whose runner-up is channel 0
    scores[0, 1] = 1.0  # over channel 0: not laid
    scores[-1] = 0.5  # the airway everywhere; column 2 is background
    labels, second = choose(scores)
    assert labels.tolist() == [AIRWAY, EVERYTHING[0], AIRWAY]
    assert second.tolist() == [EVERYTHING[LUNG], 0, 0]


def test_the_model_is_asked_for_the_airway_after_the_117_classes():
    assert len(EVERYTHING) == 117 and AIRWAY not in EVERYTHING and CHANNELS == (*EVERYTHING, AIRWAY)


def tilted_prepared(shape=(14, 12, 20)) -> tuple[sitk.Image, Prepared, torch.Tensor]:
    """A small tilted CT, a model grid covering part of it, and smooth random scores on that grid."""
    ct = make_ct(TILTED, size=(24, 20, 16), spacing=(1.0, 1.1, 2.0))
    affine = torch.eye(4, dtype=torch.float64)
    affine[:3, :3] = torch.diag(torch.tensor([1.5, 1.5, 1.5], dtype=torch.float64))
    affine[:3, 3] = torch.tensor([30.0, 25.0, 95.0], dtype=torch.float64)
    torch.manual_seed(0)
    scores = F.interpolate(torch.randn(1, len(SMALL_CHANNELS), 4, 4, 4), size=shape, mode="trilinear")[0]
    return ct, Prepared(image=torch.zeros(1, 1, *shape), affine=affine), scores


@pytest.mark.parametrize("cuts", [[20], [7, 13, 20], [1, 2, 19, 20]])
def test_original_in_streaming_equals_whole_volume(small, cuts):
    ct, prepared, scores = tilted_prepared()
    label_map = LabelMap(ct, prepared, CPU, "original")
    start = 0
    for stop in cuts:
        label_map.add(Slab(z=slice(start, stop), scores=scores[..., start:stop].clone()))
        start = stop

    ijk = torch.stack(torch.meshgrid(*[torch.arange(n) for n in ct.GetSize()], indexing="ij"), -1).reshape(-1, 3)
    xyz = label_map._to_model(ijk)
    inside = ((xyz >= -0.5) & (xyz < torch.tensor(scores.shape[1:]) - 0.5)).all(-1)
    expected, second = torch.zeros(len(ijk), dtype=torch.uint8), torch.zeros(len(ijk), dtype=torch.uint8)
    expected[inside], second[inside] = choose(mapping._interpolate(scores, xyz[inside]))
    assert 0 < inside.sum() < len(ijk)  # part of the CT is outside the grid
    assert torch.equal(label_map.labels.reshape(-1), expected)
    assert torch.equal(label_map.second.reshape(-1), second) and second.any()


@pytest.mark.parametrize("choice", ["original", "nvidia"])
def test_mapping_back_on_oblique_ct(small, choice):
    """The body comes back in place for both label choices; outside the cropped box stays 0; CT geometry kept."""
    ct = make_ct(TILTED, radii=(30, 25, 15))
    prepared = preprocess(ct, CPU)
    scores = torch.full((len(SMALL_CHANNELS), *prepared.image.shape[2:]), -1.0)
    scores[0] = prepared.image[0, 0] - 0.25  # positive inside the body: halfway between air (0) and 40 HU (0.50)
    label_map = LabelMap(ct, prepared, CPU, choice)
    cuts = list(range(0, scores.shape[-1], 7)) + [scores.shape[-1]]
    for start, stop in pairwise(cuts):
        label_map.add(Slab(z=slice(start, stop), scores=scores[..., start:stop].clone()))
    out = label_map.image()

    assert (out.GetSize(), out.GetSpacing(), out.GetOrigin()) == (ct.GetSize(), ct.GetSpacing(), ct.GetOrigin())
    assert np.allclose(out.GetDirection(), ct.GetDirection())
    labelled, body = sitk.GetArrayFromImage(out) == EVERYTHING[0], body_mask(ct)
    assert 2 * (labelled & body).sum() / (labelled.sum() + body.sum()) > 0.95
    # The 1.5 mm map (meshed instead on thick slices) is in the same place in the world.
    model_grid = label_map.model_grid_image()
    assert np.allclose(model_grid.GetSpacing(), 1.5)
    on_ct = sitk.Resample(model_grid, ct, sitk.Transform(), sitk.sitkNearestNeighbor, 0)
    labelled = sitk.GetArrayFromImage(on_ct) == EVERYTHING[0]
    assert 2 * (labelled & body).sum() / (labelled.sum() + body.sum()) > 0.95

    # Every score positive: the whole cropped box is labelled, the far corners (outside it) stay 0.
    scores[:] = 1.0
    label_map = LabelMap(ct, prepared, CPU, choice)
    label_map.add(Slab(z=slice(0, scores.shape[-1]), scores=scores))
    everything = sitk.GetArrayFromImage(label_map.image())
    assert everything[body_mask(ct)].min() > 0
    assert everything[0, 0, 0] == everything[-1, -1, -1] == 0
    # Second labels: the next channel on a tie, with the labels' geometry on both grids.
    second = label_map.image(second=True)
    assert (second.GetSize(), second.GetOrigin()) == (ct.GetSize(), ct.GetOrigin())
    assert second.GetPixelID() == sitk.sitkUInt8 and out.GetPixelID() == sitk.sitkUInt16
    assert set(np.unique(sitk.GetArrayViewFromImage(second)[body_mask(ct)])) == {CLASSES[1]}
    model_second = label_map.model_grid_image(second=True)
    assert model_second.GetOrigin() == label_map.model_grid_image().GetOrigin()
    assert np.all(sitk.GetArrayViewFromImage(model_second) == CLASSES[1])


# ---------------------------------------------------------------- real model (opt-in)


@pytest.mark.slow
def test_segment_end_to_end():
    from holo.segmentation.engines import ENGINES

    device = devices.setup()
    engine = ENGINES[SegmentationModel.nv_segment_ct]()
    engine.load(device)
    ct = make_ct(AXIAL, radii=(110, 90, 60), size=(256, 256, 120), spacing=(1.2, 1.2, 2.5))
    timer = StageTimer(device)
    labels = engine.segment(ct, timer).labels

    assert (labels.GetSize(), labels.GetSpacing(), labels.GetOrigin()) == (
        ct.GetSize(),
        ct.GetSpacing(),
        ct.GetOrigin(),
    )
    assert labels.GetPixelIDValue() == sitk.sitkUInt16
    assert {"preprocessing", "inference", "mapping back"} <= set(timer.report()["stages"])


def test_cuda_uses_deterministic_kernels(monkeypatch):
    """cudnn's autotuning picks algorithms per run: the labels would differ between runs by a few voxels."""
    import holo.segmentation.engines.nv_segment_ct as engine_module

    monkeypatch.setattr(torch.backends.cudnn, "benchmark", True)
    monkeypatch.setattr(torch.backends.cudnn, "deterministic", False)
    monkeypatch.setattr(engine_module, "ensure_weights", lambda: {engine_module.WEIGHTS: None})
    monkeypatch.setattr(engine_module.model, "build", lambda weights, device: object())
    monkeypatch.setattr(engine_module.model, "warm_up", lambda model, device: None)
    NVSegmentCT().load(devices.Device(torch.device("cuda"), "NVIDIA GeForce RTX 5060", None, None, True))
    assert torch.backends.cudnn.benchmark is False
    assert torch.backends.cudnn.deterministic is True
