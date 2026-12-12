import numpy as np
import pydicom
import pytest
import SimpleITK as sitk
from pydicom.dataset import Dataset, FileMetaDataset
from pydicom.uid import ExplicitVRLittleEndian, generate_uid
from test_ct_input import zip_upload

from holo.ct_input import read_scan
from holo.dicom_slices import SliceError, Stack, layout, multi_frame_stack, regular_image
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
