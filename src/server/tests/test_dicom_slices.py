import numpy as np
import pydicom
import pytest
import SimpleITK as sitk
from pydicom.dataset import Dataset, FileMetaDataset
from pydicom.uid import ExplicitVRLittleEndian, generate_uid
from test_ct_input import zip_upload

from holo import ct_input
from holo.ct_input import ScanTooLarge, read_scan, read_series
from holo.dicom_slices import SliceError, Stack, layout, multi_frame_stack, notes, regular_image
from holo.models import UploadType

ROW, COLUMN = np.array([1.0, 0, 0]), np.array([0, 1.0, 0])
ENHANCED_CT = "1.2.840.10008.5.1.4.1.1.2.1"


def stack(slices, positions, spacing=(1.0, 1.0)):
    return Stack(len(slices), slices.__getitem__, np.array(positions, float), ROW, COLUMN, spacing)


def test_tilt_straightened_keeps_anatomy_where_it_is():
    """Each slice starts 1 mm (one column) further along x: a bright column at column 2 of every slice is at world
    x = 2 + i, so after straightening onto the first slice's grid it is in column 2 + i."""
    slices = []
    for _ in range(4):
        image = np.zeros((3, 8), np.float32)
        image[:, 2] = 100
        slices.append(image)
    positions = [(i, 0, 2 * i) for i in range(4)]  # 1 mm across per 2 mm deep: 26.6 degrees
    found = layout(np.array(positions, float), ROW, COLUMN, (1.0, 1.0))
    assert found.tilt == pytest.approx(26.565, abs=0.01)
    array = sitk.GetArrayFromImage(regular_image(stack(slices, positions), found))
    for i in range(4):
        assert np.argmax(array[i, 1]) == 2 + i
        assert array[i, 1, 0] == (-1024 if i else 0)  # shifted in from outside: air


@pytest.mark.parametrize("direction", [1, -1])
def test_tilt_keeps_every_pixel_on_a_grown_grid(direction):
    """Each slice 1 mm (one column) further along x, either way: the grid grows by the 3 columns the last slice
    reaches past the first, before it (and its origin with it) when the shift is negative; both edge columns of every
    slice are kept, at the world x they were scanned at."""
    slices = [np.arange(8, dtype=np.float32)[np.newaxis].repeat(3, axis=0) * 10 for _ in range(4)]  # column c: 10c
    positions = [(direction * i, 0, 2 * i) for i in range(4)]
    found = layout(np.array(positions, float), ROW, COLUMN, (1.0, 1.0))
    image = regular_image(stack(slices, positions), found)
    array = sitk.GetArrayFromImage(image)
    assert array.shape == (4, 3, 11)
    origin_x = 0 if direction == 1 else -3
    assert image.GetOrigin() == pytest.approx((origin_x, 0, 0))
    for i in range(4):
        first = direction * i - origin_x  # the grid column of this slice's column 0
        assert array[i, 1, first] == 0 and array[i, 1, first + 7] == 70  # both edges kept
        assert array[i, 1, first + 3] == 30
        outside = [c for c in range(11) if not first <= c <= first + 7]
        assert (array[i, 1, outside] == -1024).all()  # no data there: air


def test_a_straight_stack_keeps_its_grid():
    positions = [(0.001 * i, 0, 2 * i) for i in range(4)]  # within the tolerance: straight
    found = layout(np.array(positions, float), ROW, COLUMN, (1.0, 1.0))
    assert found.straight and found.regular and found.shape(3, 8) == (4, 3, 8)


def test_offsets_that_come_back_are_still_lined_up():
    """Evenly spaced, offsets of 0, 1 and 0 mm: the ends are in line (no tilt), but the middle slice is off by a
    column, so the stack isn't regular and that slice is shifted back."""
    slices = []
    for _ in range(3):
        image = np.zeros((3, 8), np.float32)
        image[:, 2] = 100
        slices.append(image)
    positions = [(0, 0, 0), (1, 0, 2), (0, 0, 4)]
    found = layout(np.array(positions, float), ROW, COLUMN, (1.0, 1.0))
    assert not found.straight and not found.regular and found.tilt == pytest.approx(0)
    assert notes(found) == ["Slices offset sideways by up to 1.0 mm were lined up by resampling."]
    array = sitk.GetArrayFromImage(regular_image(stack(slices, positions), found))
    assert [int(np.argmax(array[i, 1])) for i in range(3)] == [2, 3, 2]  # the middle at world x = 3


def test_slices_sorted_by_position():
    slices = [np.full((2, 2), value, np.float32) for value in (30, 10, 20)]
    positions = [(0, 0, 3), (0, 0, 1), (0, 0, 2)]
    found = layout(np.array(positions, float), ROW, COLUMN, (1.0, 1.0))
    image = regular_image(stack(slices, positions), found)
    assert sitk.GetArrayFromImage(image)[:, 0, 0].tolist() == [10, 20, 30]
    assert image.GetOrigin() == (0, 0, 1)
    assert found.regular


def enhanced_ct(path, values, depths, positions_per_frame=True):
    """An Enhanced CT file: frame i filled with values[i] (stored + 1024, intercept -1024), at depth depths[i]."""
    meta = FileMetaDataset()
    meta.MediaStorageSOPClassUID, meta.MediaStorageSOPInstanceUID = ENHANCED_CT, generate_uid()
    meta.TransferSyntaxUID = ExplicitVRLittleEndian
    data = Dataset()
    data.file_meta = meta
    data.SOPClassUID, data.SOPInstanceUID = ENHANCED_CT, meta.MediaStorageSOPInstanceUID
    data.StudyInstanceUID, data.SeriesInstanceUID = generate_uid(), "1.2.9"
    data.Modality = "CT"
    data.Rows, data.Columns, data.NumberOfFrames = 4, 5, len(values)
    data.SamplesPerPixel, data.PhotometricInterpretation = 1, "MONOCHROME2"
    data.BitsAllocated, data.BitsStored, data.HighBit, data.PixelRepresentation = 16, 16, 15, 0
    shared = Dataset()
    measures, orientation, transform = Dataset(), Dataset(), Dataset()
    measures.PixelSpacing, measures.SliceThickness = [0.8, 0.7], 2.5
    orientation.ImageOrientationPatient = [1, 0, 0, 0, 1, 0]
    transform.RescaleSlope, transform.RescaleIntercept = 1, -1024
    shared.PixelMeasuresSequence, shared.PlaneOrientationSequence = [measures], [orientation]
    shared.PixelValueTransformationSequence = [transform]
    data.SharedFunctionalGroupsSequence = [shared]
    frames = []
    for depth in depths:
        frame, position = Dataset(), Dataset()
        position.ImagePositionPatient = [-10, -20, depth]
        frame.PlanePositionSequence = [position]
        frames.append(frame)
    data.PerFrameFunctionalGroupsSequence = frames if positions_per_frame else frames[:1]
    data.PixelData = np.stack([np.full((4, 5), v + 1024, np.uint16) for v in values]).tobytes()
    data.save_as(path, enforce_file_format=True)


def test_multi_frame_file_read(tmp_path):
    (tmp_path / "scan").mkdir()
    enhanced_ct(
        tmp_path / "scan/ct.dcm", [-480, -500, -490] + [-470] * 20, [5, 0, 2.5] + [7.5 + 2.5 * i for i in range(20)]
    )
    ct, series, said = read_scan(zip_upload(tmp_path / "scan"), UploadType.dicom)
    assert ct.GetSize() == (5, 4, 23)
    assert np.allclose(ct.GetSpacing(), (0.7, 0.8, 2.5))
    assert np.allclose(ct.GetOrigin(), (-10, -20, 0))
    assert sitk.GetArrayFromImage(ct)[:4, 0, 0].tolist() == [-500, -490, -480, -470]
    assert (series.files, series.slices, said) == (1, 23, [])


def test_multi_frame_file_without_frame_positions_rejected(tmp_path):
    (tmp_path / "scan").mkdir()
    enhanced_ct(tmp_path / "scan/ct.dcm", [0, 0, 0], [0, 2.5, 5], positions_per_frame=False)
    with pytest.raises(SliceError, match="no position for each frame"):
        multi_frame_stack([str(tmp_path / "scan/ct.dcm")])
    assert pydicom.dcmread(tmp_path / "scan/ct.dcm").NumberOfFrames == 3


def test_multi_frame_voxels_checked_on_the_filled_grid(tmp_path, monkeypatch):
    """Four 4 x 5 frames at depths 0, 1, 3 and 4 mm: 80 voxels read, 100 once the missing slice is filled in."""
    enhanced_ct(tmp_path / "ct.dcm", [0, 0, 0, 0], [0, 1, 3, 4])
    monkeypatch.setenv("HOLO_MAX_VOXELS", "80")
    with pytest.raises(ScanTooLarge, match="The scan has 100 voxels"):
        read_series([str(tmp_path / "ct.dcm")])
    monkeypatch.setenv("HOLO_MAX_VOXELS", "100")
    assert read_series([str(tmp_path / "ct.dcm")])[0].GetSize() == (5, 4, 5)


def test_multi_frame_voxels_counted_per_file_before_reading(tmp_path, monkeypatch):
    """Two files of one series, 2 and 4 frames: 120 voxels, not twice the first file's 40."""
    enhanced_ct(tmp_path / "a.dcm", [0, 0], [0, 2.5])
    enhanced_ct(tmp_path / "b.dcm", [0, 0, 0, 0], [5, 7.5, 10, 12.5])
    files = [str(tmp_path / "a.dcm"), str(tmp_path / "b.dcm")]
    monkeypatch.setenv("HOLO_MAX_VOXELS", "100")
    read = []
    monkeypatch.setattr(ct_input, "multi_frame_stack", lambda paths: read.append(paths))
    with pytest.raises(ScanTooLarge, match="The scan has 120 voxels"):
        read_series(files)
    assert read == []  # refused from the headers, before any pixels were read
