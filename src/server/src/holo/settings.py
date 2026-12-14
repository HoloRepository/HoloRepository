"""Every HOLO_* environment variable, read when asked for (README, "Settings and limits")."""

import logging
import os
import sys
from pathlib import Path

# Largest scan a job takes (memory guard): just above the largest scan tested, 192.4 M voxels (512 x 512 x 734).
MAX_VOXELS = 200_000_000
# Upload limits (disk guards): the upload as sent, a ZIP's or a .nii.gz's contents once unpacked, and a ZIP's number of
# files. One series is under 0.5 GB unpacked (MAX_VOXELS of 2-byte pixels), but a whole study exported in one ZIP (4
# contrast phases at 0.6 mm, reformats) can pass 2 GB and 10,000 files, and the server picks one series from it.
MAX_UPLOAD_MB = 8192
MAX_EXTRACTED_MB = 16384
MAX_ZIP_FILES = 50_000
# A job's time limit is 3x its estimate, at least 10 minutes (runner.py); a job with no estimate (no rates for this
# device type yet, or its size couldn't be worked out) gets this: long enough for a large scan on a slow CPU.
JOB_LIMIT_WITHOUT_ESTIMATE_MIN = 120


def data_dir() -> Path:
    """Server data folder: $HOLO_DATA_DIR, or the per-user app-data folder."""
    if value := os.environ.get("HOLO_DATA_DIR"):
        return Path(value).expanduser()
    if sys.platform == "darwin":
        base = Path.home() / "Library" / "Application Support"
    elif sys.platform == "win32":
        base = Path(os.environ["LOCALAPPDATA"])
    else:
        base = Path(os.environ.get("XDG_DATA_HOME", Path.home() / ".local" / "share"))
    return base / "HoloRepository"


def log_level() -> int:
    """$HOLO_LOG_LEVEL (any case), INFO when unset or unknown."""
    name = os.environ.get("HOLO_LOG_LEVEL", "INFO").upper()
    return logging.getLevelNamesMapping().get(name, logging.INFO)


def totalseg_license() -> str | None:
    """$HOLO_TOTALSEG_LICENSE: a TotalSegmentator licence number (`aca_` and 14 more characters) for the licensed
    add-ons, or None when unset or not in that form (README, "Add-ons")."""
    value = os.environ.get("HOLO_TOTALSEG_LICENSE", "").strip()
    if not value:
        return None
    if not (value.startswith("aca_") and len(value) == 18):
        logging.getLogger(__name__).warning("HOLO_TOTALSEG_LICENSE ignored: not a TotalSegmentator licence number")
        return None
    return value


def max_voxels() -> int:
    """$HOLO_MAX_VOXELS, or MAX_VOXELS."""
    return int(os.environ.get("HOLO_MAX_VOXELS", MAX_VOXELS))


def max_upload_bytes() -> int:
    """$HOLO_MAX_UPLOAD_MB, or MAX_UPLOAD_MB, in bytes."""
    return int(os.environ.get("HOLO_MAX_UPLOAD_MB", MAX_UPLOAD_MB)) * 2**20


def max_extracted_bytes() -> int:
    """$HOLO_MAX_EXTRACTED_MB, or MAX_EXTRACTED_MB, in bytes."""
    return int(os.environ.get("HOLO_MAX_EXTRACTED_MB", MAX_EXTRACTED_MB)) * 2**20


def max_zip_files() -> int:
    """$HOLO_MAX_ZIP_FILES, or MAX_ZIP_FILES."""
    return int(os.environ.get("HOLO_MAX_ZIP_FILES", MAX_ZIP_FILES))


def job_limit_without_estimate() -> float:
    """$HOLO_JOB_LIMIT_WITHOUT_ESTIMATE_MIN, or JOB_LIMIT_WITHOUT_ESTIMATE_MIN, in seconds."""
    return float(os.environ.get("HOLO_JOB_LIMIT_WITHOUT_ESTIMATE_MIN", JOB_LIMIT_WITHOUT_ESTIMATE_MIN)) * 60
