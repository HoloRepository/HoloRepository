"""The shared label list (labels.json, from tools/make_labels.py): the same ids and names for every model."""

import json
from collections.abc import Mapping
from pathlib import Path
from typing import NamedTuple


class Label(NamedTuple):
    name: str
    parent: int | None


def _load() -> tuple[dict[int, Label], dict[str, int]]:
    raw = json.loads((Path(__file__).parent / "labels.json").read_text(encoding="utf-8"))
    by_id = {int(i): Label(entry["name"], entry["parent"]) for i, entry in raw.items()}
    by_name = {label.name: i for i, label in by_id.items()}
    if len(by_name) != len(by_id):
        raise ValueError("labels.json has duplicate names")
    return by_id, by_name


BY_ID, BY_NAME = _load()


def family(*label_ids: int) -> frozenset[int]:
    """The labels and every label inside them: their parts, and their parts' parts (the heart and its chambers)."""
    found = set(label_ids)
    while grown := {i for i, label in BY_ID.items() if label.parent in found} - found:
        found |= grown
    return frozenset(found)


def ancestors(label_id: int) -> tuple[int, ...]:
    """The organs the label is a part of, nearest first (a lens: its eye)."""
    chain = []
    while (label_id := BY_ID[label_id].parent) is not None:
        chain.append(label_id)
    return tuple(chain)


def id_of(name: str) -> int:
    if name not in BY_NAME:
        raise KeyError(f"Unknown label name '{name}'")
    return BY_NAME[name]


def name_of(label_id: int) -> str:
    if label_id not in BY_ID:
        raise KeyError(f"Unknown label id {label_id}")
    return BY_ID[label_id].name


def table_for(
    voxels: Mapping[int, int], voxel_ml: float, tissues: Mapping[int, str]
) -> dict[str, dict[str, str | int | float | None]]:
    """The job's labels.json: {"<id>": {"name", "parent", "ml", "tissue"}} from each id's voxel count, background
    skipped. `ml` to a thousandth: clients round it for display (the viewer's "< 0.1 mL"). `tissue` from `tissues`
    (texturing's map, which the viewer groups organs by), "other" for ids it lacks: clients group by it too."""
    present = sorted((int(i), int(n)) for i, n in voxels.items() if int(i) != 0)
    return {
        str(i): {
            "name": name_of(i),
            "parent": BY_ID[i].parent,
            "ml": round(n * voxel_ml, 3),
            "tissue": str(tissues.get(i, "other")),
        }
        for i, n in present
    }
