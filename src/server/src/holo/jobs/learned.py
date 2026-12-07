"""The time estimates' rates (eta.Rates) learned from finished jobs, kept in the data folder across restarts.

One entry per device ("cuda: NVIDIA GeForce RTX 5060", "cpu: Apple M4"): another device, or the CPU when the GPU
can't be used, learns its own. A missing, unreadable or outdated file only means starting from the defaults again.
"""

import json
import logging
import math
from dataclasses import asdict, replace
from pathlib import Path
from tempfile import NamedTemporaryFile
from typing import Any

from holo.devices import Device
from holo.jobs.eta import Rates
from holo.settings import data_dir

log = logging.getLogger(__name__)

FILE = "learned.json"


def path() -> Path:
    return data_dir() / FILE


def key(device: Device) -> str:
    return f"{device.type}: {device.name}"


def load(device: Device, defaults: Rates | None) -> Rates | None:
    """This device's learned rates, None when there are none. The rates of an add-on learned nowhere yet come from
    `defaults`."""
    entry = _read().get(key(device))
    if not isinstance(entry, dict) or (saved := entry.get("rates")) is None:
        return None
    try:
        rates = Rates(**saved)
        rates = replace(rates, addons=(defaults.addons if defaults else {}) | rates.addons)
        _check(rates.inference, rates.preparing, rates.finishing, *rates.addons.values())
    except TypeError, ValueError:
        log.warning("Learned time estimates for %s unreadable: starting from the defaults", key(device), exc_info=True)
        return None
    return rates


def save(device: Device, rates: Rates) -> None:
    """Replace this device's entry, keeping the others'; written whole, so a crash never leaves half a file."""
    learned = _read()
    learned[key(device)] = {"rates": asdict(rates)}
    folder = path().parent
    folder.mkdir(parents=True, exist_ok=True)
    with NamedTemporaryFile(mode="w", encoding="utf-8", dir=folder, delete_on_close=False) as tmp:
        json.dump(learned, tmp, indent=2)
        tmp.close()
        Path(tmp.name).replace(path())


def _read() -> dict[str, Any]:
    try:
        learned = json.loads(path().read_text(encoding="utf-8"))
    except FileNotFoundError:
        return {}
    except OSError, ValueError:
        log.warning("%s unreadable: starting from the defaults", path(), exc_info=True)
        return {}
    return learned if isinstance(learned, dict) else {}


def _check(*values: Any) -> None:
    """Every value a finite number at least 0 (no bools, no NaN, no infinity: `1e999` in the file)."""
    for value in values:
        if isinstance(value, bool) or not isinstance(value, (int, float)) or not (0 <= value < math.inf):
            raise ValueError(f"not a finite number at least 0: {value!r}")
