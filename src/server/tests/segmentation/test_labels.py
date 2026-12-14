import json
from pathlib import Path

import pytest

from holo.segmentation import labels
from holo.segmentation.engines.nv_segment_ct.weights import weights_dir
from holo.segmentation.postprocess import SINGLE_PIECE_ORGANS

LABELS_JSON = Path(labels.__file__).parent / "labels.json"
# Organ names the add-ons and post-processing ask for.
ADDON_NAMES = [
    "liver", "spleen", "colon", "left kidney", "right kidney", "left kidney cyst", "right kidney cyst", "hepatic vessel",
]  # fmt: skip
NAMES_USED = list(dict.fromkeys([*SINGLE_PIECE_ORGANS, *ADDON_NAMES]))


def test_labels_json_is_consistent():
    pairs = json.loads(LABELS_JSON.read_text(encoding="utf-8"), object_pairs_hook=lambda p: p)  # keeps duplicate keys
    ids = [int(i) for i, _ in pairs]
    names = [dict(entry)["name"] for _, entry in pairs]
    assert len(ids) == len(set(ids)) and all(i > 0 for i in ids)
    assert len(names) == len(set(names))
    assert all(label.parent in labels.BY_ID for label in labels.BY_ID.values() if label.parent is not None)


def test_matches_nv_segment_ct_metadata():
    metadata = weights_dir() / "metadata.json"
    if not metadata.is_file():
        pytest.skip("NV-Segment-CT weights not downloaded")
    channels = json.loads(metadata.read_text(encoding="utf-8"))["network_data_format"]["outputs"]["pred"]["channel_def"]
    expected = {int(i): name for i, name in channels.items() if int(i) != 0}
    assert {i: labels.name_of(i) for i in range(1, 133)} == expected


@pytest.mark.parametrize("name", NAMES_USED)
def test_names_used_elsewhere_resolve(name):
    assert labels.name_of(labels.id_of(name)) == name


def test_parents():
    parent_of = {name: labels.BY_ID[labels.id_of(name)].parent for name in NAMES_USED}
    assert parent_of["left kidney cyst"] == labels.id_of("left kidney")
    assert parent_of["right kidney cyst"] == labels.id_of("right kidney")
    assert parent_of["hepatic vessel"] == labels.id_of("liver")
    assert parent_of["liver"] is None


def test_table_for_returns_present_ids_with_their_volumes_and_tissues():
    assert labels.table_for({0: 900, 116: 3, 1: 1500}, voxel_ml=1.5, tissues={1: "liver"}) == {
        "1": {"name": "liver", "parent": None, "ml": 2250.0, "tissue": "liver"},
        "116": {"name": "left kidney cyst", "parent": 14, "ml": 4.5, "tissue": "other"},
    }


def test_table_for_gives_add_on_structures_the_tissue_the_viewer_groups_them_by():
    from holo.processing.texturing import LABELS

    ids = {
        labels.id_of(name): 1
        for name in ("coronary arteries", "frontal lobe", "left atrium", "hyoid", "left optic nerve")
    }
    tissues = {entry["name"]: entry["tissue"] for entry in labels.table_for(ids, 1.0, LABELS).values()}
    assert tissues == {
        "coronary arteries": "artery",
        "frontal lobe": "brain",
        "left atrium": "heart",
        "hyoid": "bone",
        "left optic nerve": "nerve",
    }


def test_table_for_keeps_volumes_to_a_thousandth_of_a_ml():
    assert (
        labels.table_for({1: 75}, voxel_ml=0.001, tissues={})["1"]["ml"] == 0.075
    )  # shown as "< 0.1 mL", not "0.1 mL"
    assert labels.table_for({1: 1}, voxel_ml=0.0003375, tissues={})["1"]["ml"] == 0.0


def test_unknown_name_or_id_raises():
    with pytest.raises(KeyError, match="Unknown label name"):
        labels.id_of("not an organ")
    with pytest.raises(KeyError, match="Unknown label id"):
        labels.name_of(9999)
    with pytest.raises(KeyError):
        labels.table_for({9999: 1}, voxel_ml=1.0, tissues={})


def test_family_and_ancestors():
    heart, eye, lens = (labels.id_of(n) for n in ("heart", "left eye", "left eye lens"))
    chambers = {
        labels.id_of(n) for n in ("myocardium", "left atrium", "left ventricle", "right atrium", "right ventricle")
    }
    assert labels.family(heart) == {heart, *chambers}
    assert labels.family(eye) == {eye, lens} and labels.ancestors(lens) == (eye,) and labels.ancestors(eye) == ()
    assert labels.family(labels.id_of("aorta")) == {labels.id_of("aorta")}
