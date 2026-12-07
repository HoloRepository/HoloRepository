"""Write src/holo/segmentation/labels.json from NV-Segment-CT's metadata.json (not shipped).

Run from src/server: uv run python tools/make_labels.py

Ids and names exactly as metadata.json, background left out, then the structures only add-ons find (ADD_ONS,
numbered on from the last). Parents only where a structure sits inside an organ that is itself output.
"""

import json
from pathlib import Path

import holo.segmentation
from holo.segmentation.engines.nv_segment_ct.weights import ensure_weights

OUT = Path(holo.segmentation.__file__).parent / "labels.json"
PARENTS = {
    "left kidney cyst": "left kidney",
    "right kidney cyst": "right kidney",
    "hepatic vessel": "liver",
}
# Found only by add-ons (segmentation/addons.py), in this order; append only, so ids never change.
ADD_ONS = (
    "lung arteries",
    "lung veins",
    "left internal carotid artery",
    "right internal carotid artery",
    "left internal jugular vein",
    "right internal jugular vein",
    "coronary arteries",
    "pulmonary artery",  # no longer written (its add-on was dropped): kept so later ids stay
    "celiac trunk",
    "superior mesenteric artery",
    "renal arteries",
    "venous sinuses",
)


def main() -> None:
    metadata = json.loads(ensure_weights()["metadata.json"].read_text(encoding="utf-8"))
    names = {int(i): name for i, name in metadata["network_data_format"]["outputs"]["pred"]["channel_def"].items()}
    names.pop(0)  # background is implicit
    if clash := set(ADD_ONS) & set(names.values()):
        raise SystemExit(f"Add-on names already in metadata.json: {sorted(clash)}")
    names |= {max(names) + 1 + n: name for n, name in enumerate(ADD_ONS)}
    ids = {name: i for i, name in names.items()}
    labels = {str(i): {"name": names[i], "parent": ids.get(PARENTS.get(names[i]))} for i in sorted(names)}
    missing = [name for pair in PARENTS.items() for name in pair if name not in ids]
    if missing:
        raise SystemExit(f"Names not in metadata.json: {missing}")
    lines = [f"  {json.dumps(i)}: {json.dumps(entry)}" for i, entry in labels.items()]  # one label per line
    OUT.write_text("{\n" + ",\n".join(lines) + "\n}\n", encoding="utf-8")
    print(f"Wrote {len(labels)} labels to {OUT}")


if __name__ == "__main__":
    main()
