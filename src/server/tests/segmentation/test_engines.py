import pytest

from holo.models import SegmentationAddon, SegmentationModel
from holo.segmentation.addons import ADDONS, AddOn
from holo.segmentation.engines import ENGINES, Engine


@pytest.mark.parametrize("model", list(SegmentationModel))
def test_every_model_has_an_engine(model):
    assert issubclass(ENGINES[model], Engine)


def test_engines_describe_themselves():
    assert all(engine().describe()["engine"] == model for model, engine in ENGINES.items())


def test_addons_table():
    assert list(ADDONS) == [  # run order
        "kidney", "liver", "heart_chambers", "lung_vessels", "airway_wall", "neck_vessels", "larynx",
        "coronary_arteries", "abdominal_arteries", "venous_sinuses", "brain_regions", "head_glands",
    ]  # fmt: skip
    assert [str(addon) for addon in SegmentationAddon] == list(ADDONS)  # the API offers exactly these
    assert all(issubclass(addon, AddOn) for addon in ADDONS.values())


def test_unknown_model_or_addon_raises():
    with pytest.raises(ValueError):
        SegmentationModel("not-a-model")
    with pytest.raises(KeyError):
        ADDONS["not-an-addon"]
