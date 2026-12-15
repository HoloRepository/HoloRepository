import logging
import math
import re
import shutil
import stat
import tempfile
import zipfile
import zlib
from collections.abc import Generator
from contextlib import contextmanager
from dataclasses import asdict, dataclass
from pathlib import Path, PurePosixPath
from typing import Any, BinaryIO

import numpy as np
import SimpleITK as sitk

from holo.dicom_slices import SliceError, Stack, layout, multi_frame_stack, notes, regular_image
from holo.models import UploadType
from holo.settings import max_extracted_bytes, max_voxels, max_zip_files

log = logging.getLogger(__name__)

DRIVE = re.compile(r"^[A-Za-z]:")
# Errors zipfile raises for a damaged, encrypted or unsupported archive.
ZIP_ERRORS = (zipfile.BadZipFile, zlib.error, EOFError, RuntimeError, NotImplementedError)

MODALITY, POSITION, ORIENTATION, FRAMES = "0008|0060", "0020|0032", "0020|0037", "0028|0008"
IMAGE_TYPE, KERNEL, THICKNESS = "0008|0008", "0018|1210", "0018|0050"
DESCRIPTION, NUMBER = "0008|103e", "0020|0011"
MIN_SLICES = 20  # fewer: a localiser, a test shot or a short reformat; ranked after every longer series
TARGET_THICKNESS = 1.5  # mm, the model's grid: thinner gains it little and costs time and memory
AXIAL = 0.9  # |slice normal . z| above this is axial (within about 25 degrees)
# Sharp (bone or lung) reconstruction kernels, which show organs noisier than soft-tissue ones. By vendor: GE and
# others name them; Siemens B/Br/Bv/I/Ir/H/Hr/Qr 50 and up and every Bl (lung); Philips D, E, L and Y*; Canon/Toshiba
# FC30 and up.
SHARP_WORDS = ("BONE", "LUNG", "SHARP", "DETAIL", "EDGE")
SHARP_KERNEL = re.compile(r"^(?:[BIHQ][RV]?[5-9]\d|BL\d\d|FC[3-9]\d|Y[A-Z]?|[DEL])(?:[^A-Z0-9]|[A-Z]?$)")
GZIP_MAGIC = b"\x1f\x8b"
INT16_MIN, INT16_MAX = -32768, 32767


class UploadError(Exception):
    """Rejected upload, the message is shown to the client"""


class UploadTooLarge(UploadError):
    """Over one of this server's upload limits (413 rather than 400); the message says which."""


class ScanTooLarge(UploadError):
    """More voxels than max_voxels() (413 rather than 400)."""

    def __init__(self, voxels: int, limit: int) -> None:
        super().__init__(f"The scan has {voxels:,} voxels, over this server's limit of {limit:,}.")


@dataclass(frozen=True)
class Series:
    """What a DICOM series' first file says about it, for choosing one and for the job's record."""

    uid: str
    files: int
    slices: int  # files, or frames for multi-frame files
    modality: str
    image_type: tuple[str, ...]
    axial: bool | None  # None: no orientation
    kernel: str | None
    thickness: float | None  # mm
    description: str | None
    number: str | None

    def rank(self) -> tuple[Any, ...]:
        """Sort key, best first (decided 2026-12-12): long CT series, ORIGINAL over DERIVED, axial, a soft-tissue
        kernel, slice thickness closest to TARGET_THICKNESS, then the most files, then the lowest UID."""
        usable = self.modality == "CT" and "LOCALIZER" not in self.image_type and self.slices >= MIN_SLICES
        derived = "DERIVED" in self.image_type or "SECONDARY" in self.image_type
        distance = abs(self.thickness - TARGET_THICKNESS) if self.thickness else math.inf
        return (not usable, derived, self.axial is False, sharp_kernel(self.kernel), distance, -self.files,
                uid_order(self.uid))  # fmt: skip

    def record(self) -> dict[str, Any]:
        """For run.json."""
        found = asdict(self)
        found["image_type"] = "\\".join(self.image_type)
        return {key: value for key, value in found.items() if value not in (None, "")}


def sharp_kernel(name: str | None) -> bool:
    """A bone or lung kernel by its name; False for soft-tissue and unknown names."""
    if not name:
        return False
    name = name.strip().upper()
    return any(word in name for word in SHARP_WORDS) or bool(SHARP_KERNEL.match(name))


def _megabytes(size: int) -> str:
    return f"{size / 2**20:,.0f} MB"


def read_upload(file: BinaryIO, file_type: UploadType) -> sitk.Image:
    """ZIP of DICOM or NIfTI → Int16 HU CT, original grid."""
    return read_scan(file, file_type)[0]


def read_scan(file: BinaryIO, file_type: UploadType) -> tuple[sitk.Image, Series | None, list[str]]:
    """read_upload, with the DICOM series used (None for NIfTI) and what was corrected to read it (a gantry tilt,
    missing slices), for the job's warnings. ScanTooLarge over max_voxels()."""
    series, said = None, []
    if file_type == UploadType.dicom:
        with extracted_zip(file) as folder:
            image, series, said = read_dicom(folder)
    else:
        image = read_nifti(file)
        check_voxels(math.prod(image.GetSize()))
    return standardise(image), series, said


def check_voxels(voxels: int) -> None:
    if voxels > (limit := max_voxels()):
        raise ScanTooLarge(voxels, limit)


@contextmanager
def extracted_zip(file: BinaryIO) -> Generator[Path]:
    """Extract a ZIP upload into a temporary folder that is deleted afterwards, also on error.

    The whole upload is rejected if any entry is a symlink or would land outside the folder, and with UploadTooLarge if
    it holds more files than max_zip_files() or unpacks to more than max_extracted_bytes(): checked from the listing
    first, then counted while unpacking, so a ZIP whose listing understates its sizes is stopped all the same.
    """
    file.seek(0)
    if not zipfile.is_zipfile(file):
        raise UploadError("The DICOM upload is not a ZIP file")
    file.seek(0)
    with tempfile.TemporaryDirectory(prefix="holo-upload-") as temp:
        root = Path(temp).resolve()
        try:
            with zipfile.ZipFile(file) as archive:
                infos = archive.infolist()
                files, limit = sum(not info.is_dir() for info in infos), max_zip_files()
                if files > limit:
                    raise UploadTooLarge(f"The ZIP has {files:,} files, over this server's limit of {limit:,}")
                room = max_extracted_bytes()
                if (size := sum(info.file_size for info in infos)) > room:
                    raise UploadTooLarge(
                        f"The ZIP unpacks to {_megabytes(size)}, over this server's limit of {_megabytes(room)}"
                    )
                entries = [(info, safe_target(root, info)) for info in infos]
                for info, target in entries:
                    if info.is_dir():
                        target.mkdir(parents=True, exist_ok=True)
                        continue
                    target.parent.mkdir(parents=True, exist_ok=True)
                    with archive.open(info) as source, target.open("wb") as out:
                        room = _copy_within(source, out, room)  # streamed, never the whole file in memory
        except ZIP_ERRORS as error:
            raise UploadError("The ZIP file is damaged or can't be read") from error
        yield root


def _copy_within(source: BinaryIO, out: BinaryIO, room: int) -> int:
    """Copies source to out in pieces; UploadTooLarge past `room` bytes. Returns the room left."""
    while piece := source.read(2**20):
        room -= len(piece)
        if room < 0:
            raise UploadTooLarge(
                f"The ZIP unpacks to more than this server's limit of {_megabytes(max_extracted_bytes())}"
            )
        out.write(piece)
    return room


def safe_target(root: Path, info: zipfile.ZipInfo) -> Path:
    """Where an entry goes inside root; UploadError if it is a symlink or escapes root."""
    name = info.filename.replace("\\", "/")
    if stat.S_ISLNK(info.external_attr >> 16):
        raise UploadError(f"The ZIP contains a symbolic link ('{info.filename}'), which is not allowed")
    if PurePosixPath(name).is_absolute() or DRIVE.match(name):
        raise UploadError(f"The ZIP contains an absolute path ('{info.filename}'), which is not allowed")
    target = (root / name).resolve()
    if not target.is_relative_to(root):
        raise UploadError(f"The ZIP contains a path outside its folder ('{info.filename}'), which is not allowed")
    return target


def read_dicom(folder: Path) -> tuple[sitk.Image, Series, list[str]]:
    """The best-ranked series in the folder tree that can be used (Series.rank), read in HU. When one is rejected the
    next is tried; if none can be used, the best-ranked one's UploadError."""
    ranked = rank_series(find_series(folder))
    first_error: UploadError | None = None
    for series, files in ranked:
        try:
            image, said = read_series(files)
        except UploadError as error:
            log.info(
                "DICOM: series %s (%s) can't be used: %s", series.uid, series.description or "no description", error
            )
            first_error = first_error or error
            continue
        log.info(
            "DICOM: %d series, using %s (%s, %d files, %s mm, kernel %s)", len(ranked), series.uid,
            series.description or "no description", series.files, series.thickness or "?", series.kernel or "?",
        )  # fmt: skip
        return image, series, said
    assert first_error is not None
    raise first_error


def rank_series(series: dict[str, list[str]]) -> list[tuple[Series, list[str]]]:
    """Every series with its files, best first (Series.rank)."""
    found = []
    for uid, files in series.items():
        try:
            found.append((describe(uid, files), files))
        except RuntimeError:  # unreadable first file: last, and reading it gives the reason
            found.append((Series(uid, len(files), len(files), "unknown", (), None, None, None, None, None), files))
    return sorted(found, key=lambda item: item[0].rank())


def describe(uid: str, files: list[str]) -> Series:
    first = header(files[0])

    def tag(key: str) -> str | None:
        return (first.GetMetaData(key).strip() or None) if first.HasMetaDataKey(key) else None

    axial = None
    if orientation := tag(ORIENTATION):
        try:
            cosines = np.array(orientation.split("\\"), dtype=float)
            axial = bool(abs(np.cross(cosines[:3], cosines[3:])[2]) > AXIAL)
        except ValueError:
            pass
    try:
        thickness = float(tag(THICKNESS) or "nan")
    except ValueError:
        thickness = math.nan
    frames = tag(FRAMES)
    return Series(
        uid=uid, files=len(files), slices=len(files) * (int(frames) if frames and frames.isdigit() else 1),
        modality=tag(MODALITY) or "unknown",
        image_type=tuple(part.strip().upper() for part in (tag(IMAGE_TYPE) or "").split("\\") if part.strip()),
        axial=axial, kernel=tag(KERNEL), thickness=None if math.isnan(thickness) or thickness <= 0 else thickness,
        description=tag(DESCRIPTION), number=tag(NUMBER),
    )  # fmt: skip


def read_series(files: list[str]) -> tuple[sitk.Image, list[str]]:
    """One series' files read in HU on a regular grid, with what was corrected (dicom_slices); UploadError if it can't
    be used (ScanTooLarge over max_voxels())."""
    try:
        first = header(files[0])
        modality = first.GetMetaData(MODALITY).strip() if first.HasMetaDataKey(MODALITY) else "unknown"
        if modality != "CT":
            raise UploadError(f"The DICOM series is '{modality}', not CT")
        width, height = first.GetSize()[:2]
        if frame_count(first) > 1:  # Enhanced CT: every slice in one file
            # before reading them: each file's own frame count (a series' files needn't hold as many each)
            check_voxels(width * height * sum(frame_count(header(name)) for name in files))
            stack = multi_frame_stack(files)
            found = layout(stack.positions, stack.row, stack.column, stack.spacing)
            check_voxels(math.prod(found.shape(height, width)))  # filled in and grown, before it is made
            return regular_image(stack, found), notes(found)
        if len(files) < 2:
            raise UploadError("The DICOM series has only one slice; a 3D CT scan is needed")
        check_voxels(width * height * len(files))  # before reading it
        positions, row, column, spacing = slice_geometry(files)
        found = layout(positions, row, column, spacing)
        check_voxels(math.prod(found.shape(height, width)))  # filled in and grown, before it is made
        reader = sitk.ImageSeriesReader()
        if found.regular:
            reader.SetFileNames([files[i] for i in found.order])
            return reader.Execute(), []  # rescale slope and intercept applied, so values are HU
        reader.SetFileNames(files)  # in file order, as the positions
        pixels = sitk.GetArrayFromImage(reader.Execute())
        stack = Stack(len(files), pixels.__getitem__, positions, row, column, spacing)
        return regular_image(stack, found), notes(found)
    except SliceError as error:
        raise UploadError(str(error)) from error
    except RuntimeError as error:  # SimpleITK's error for unreadable files
        raise UploadError("The DICOM files can't be read") from error


def frame_count(image_header: sitk.ImageFileReader) -> int:
    """Frames in one DICOM file, from its header: 1 unless it says more."""
    frames = image_header.GetMetaData(FRAMES).strip() if image_header.HasMetaDataKey(FRAMES) else "1"
    return int(frames) if frames.isdigit() and int(frames) > 0 else 1


def find_series(folder: Path) -> dict[str, list[str]]:
    """Files per series UID, from every folder (GDCM only looks in one folder at a time)."""
    series: dict[str, list[str]] = {}
    folders = {path.parent for path in folder.rglob("*") if path.is_file()}  # skip folders with no files
    for directory in sorted(folders):
        for uid in sitk.ImageSeriesReader.GetGDCMSeriesIDs(str(directory)):
            series.setdefault(uid, []).extend(sitk.ImageSeriesReader.GetGDCMSeriesFileNames(str(directory), uid))
    if not series:
        raise UploadError("The ZIP contains no DICOM series")
    return series


def uid_order(uid: str) -> tuple[int, ...]:
    """UIDs are dotted numbers; compare them as numbers, so 1.2.8 comes before 1.2.10."""
    return tuple(int(part) if part.isdigit() else -1 for part in uid.split("."))


def slice_geometry(files: list[str]) -> tuple[np.ndarray, np.ndarray, np.ndarray, tuple[float, float]]:
    """Each file's slice position, and the first file's row and column directions and pixel spacing."""
    headers = [header(name) for name in files]
    if not all(h.HasMetaDataKey(POSITION) and h.HasMetaDataKey(ORIENTATION) for h in headers):
        raise UploadError("The DICOM files have no slice positions")
    orientation = np.array(headers[0].GetMetaData(ORIENTATION).split("\\"), dtype=float)
    positions = np.array([h.GetMetaData(POSITION).split("\\") for h in headers], dtype=float)
    spacing = headers[0].GetSpacing()[:2]
    return positions, orientation[:3], orientation[3:], (float(spacing[0]), float(spacing[1]))


def check_unpacked_size(path: Path) -> None:
    """UploadTooLarge when the NIfTI file's image, by its header, takes more than max_extracted_bytes() once read (a
    small .nii.gz can unpack to many GB); RuntimeError when it isn't NIfTI."""
    reader = sitk.ImageFileReader()
    reader.SetImageIO("NiftiImageIO")
    reader.SetFileName(str(path))
    reader.ReadImageInformation()
    sample = sitk.GetArrayViewFromImage(sitk.Image([1] * reader.GetDimension(), reader.GetPixelID()))
    size = int(np.prod(reader.GetSize(), dtype=np.int64)) * sample.itemsize * max(1, reader.GetNumberOfComponents())
    if size > (room := max_extracted_bytes()):
        raise UploadTooLarge(
            f"The NIfTI image takes {_megabytes(size)}, over this server's limit of {_megabytes(room)}"
        )


def read_nifti(file: BinaryIO) -> sitk.Image:
    """One NIfTI file (.nii or .nii.gz, told apart by content) as a 3D image; 4D keeps the first time point."""
    file.seek(0)
    suffix = ".nii.gz" if file.read(2) == GZIP_MAGIC else ".nii"
    file.seek(0)
    with tempfile.TemporaryDirectory(prefix="holo-upload-") as temp:
        path = Path(temp) / f"upload{suffix}"
        with path.open("wb") as out:
            shutil.copyfileobj(file, out)  # SimpleITK reads from a path; streamed, not held in memory
        try:
            check_unpacked_size(path)
            image = sitk.ReadImage(str(path), imageIO="NiftiImageIO")  # fails unless the content is NIfTI
        except RuntimeError as error:
            raise UploadError("The file is not a NIfTI file or is damaged") from error
    if image.GetNumberOfComponentsPerPixel() != 1:
        raise UploadError("The NIfTI file is not a grey-level scan")
    if image.GetDimension() == 4:
        size = image.GetSize()
        if size[3] > 1:
            log.info("NIfTI: 4D with %d time points, using the first", size[3])
        extract = sitk.ExtractImageFilter()
        extract.SetSize([*size[:3], 0])
        extract.SetIndex([0, 0, 0, 0])
        extract.SetDirectionCollapseToStrategy(extract.DIRECTIONCOLLAPSETOSUBMATRIX)  # keep the 3D orientation
        image = extract.Execute(image)
    if image.GetDimension() != 3 or min(image.GetSize()) < 2:
        raise UploadError("The NIfTI file is not a 3D scan")
    return image


def standardise(image: sitk.Image) -> sitk.Image:
    """Int16 HU, rounded and clipped to the Int16 range; size, spacing, origin and direction unchanged."""
    if image.GetPixelID() == sitk.sitkInt16:
        return image
    if image.GetPixelID() in (sitk.sitkFloat32, sitk.sitkFloat64):
        image = sitk.Round(image)  # float NIfTI: changes values by under 0.5 HU
    stats = sitk.MinimumMaximumImageFilter()
    stats.Execute(image)
    if stats.GetMinimum() < INT16_MIN or stats.GetMaximum() > INT16_MAX:
        log.warning("CT values %g to %g clipped to the Int16 range", stats.GetMinimum(), stats.GetMaximum())
    return sitk.Clamp(image, sitk.sitkInt16, INT16_MIN, INT16_MAX)


def header(path: str) -> sitk.ImageFileReader:
    reader = sitk.ImageFileReader()
    reader.SetFileName(path)
    reader.ReadImageInformation()
    return reader


def write_ct(image: sitk.Image, path: Path) -> None:
    """Saves ct.nii, uncompressed"""
    sitk.WriteImage(image, str(path), useCompression=False)


def ras_affine(image: sitk.Image) -> np.ndarray:
    """Voxel index (i, j, k) → RAS millimetres: SimpleITK's LPS geometry with the first two axes flipped."""
    affine = np.eye(4)
    affine[:3, :3] = np.reshape(image.GetDirection(), (3, 3)) @ np.diag(image.GetSpacing())
    affine[:3, 3] = image.GetOrigin()
    return np.diag([-1.0, -1.0, 1.0, 1.0]) @ affine
