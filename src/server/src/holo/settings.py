"""Every HOLO_* environment variable, read when asked for (README, "Settings and limits")."""

import logging
import os
import sys
from pathlib import Path

# Largest scan a job takes (memory guard): just above the largest scan tested, 192.4 M voxels (512 x 512 x 734).
MAX_VOXELS = 200_000_000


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
