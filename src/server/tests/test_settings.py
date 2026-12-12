import sys
from pathlib import Path

import pytest

from holo.settings import data_dir


def test_env_var_wins(monkeypatch, tmp_path):
    monkeypatch.setenv("HOLO_DATA_DIR", str(tmp_path))
    assert data_dir() == tmp_path


@pytest.mark.parametrize(
    ("platform", "env", "expected"),
    [
        ("darwin", {}, Path.home() / "Library" / "Application Support" / "HoloRepository"),
        ("win32", {"LOCALAPPDATA": "/appdata"}, Path("/appdata") / "HoloRepository"),
        ("linux", {}, Path.home() / ".local" / "share" / "HoloRepository"),
        ("linux", {"XDG_DATA_HOME": "/xdg"}, Path("/xdg") / "HoloRepository"),
    ],
)
def test_default_per_platform(monkeypatch, platform, env, expected):
    for name in ("HOLO_DATA_DIR", "XDG_DATA_HOME"):
        monkeypatch.delenv(name, raising=False)
    for name, value in env.items():
        monkeypatch.setenv(name, value)
    monkeypatch.setattr(sys, "platform", platform)
    assert data_dir() == expected


@pytest.mark.parametrize(
    ("value", "expected"),
    [
        (None, None),
        ("  ", None),
        ("aca_ABCDEFGHIJ1234", "aca_ABCDEFGHIJ1234"),
        (" aca_ABCDEFGHIJ1234\n", "aca_ABCDEFGHIJ1234"),  # pasted with a newline
        ("aca_short", None),  # not a licence number: ignored, with a warning
        ("xyz_ABCDEFGHIJ1234", None),
    ],
)
def test_totalseg_license(monkeypatch, value, expected):
    from holo.settings import totalseg_license

    if value is None:
        monkeypatch.delenv("HOLO_TOTALSEG_LICENSE", raising=False)
    else:
        monkeypatch.setenv("HOLO_TOTALSEG_LICENSE", value)
    assert totalseg_license() == expected
