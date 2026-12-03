import pytest

from holo.models import SegmentationModel
from holo.segmentation.addons import ADDONS, AddOn
from holo.segmentation.engines import ENGINES, Engine


@pytest.mark.parametrize("model", list(SegmentationModel))
def test_every_model_has_an_engine(model):
    assert issubclass(ENGINES[model], Engine)


def test_engines_describe_themselves():
    assert all(engine().describe()["engine"] == model for model, engine in ENGINES.items())


def test_addons_table():
    assert list(ADDONS) == ["kidney", "liver"]  # run order
    assert all(issubclass(addon, AddOn) for addon in ADDONS.values())


def test_unknown_model_or_addon_raises():
    with pytest.raises(ValueError):
        SegmentationModel("not-a-model")
    with pytest.raises(KeyError):
        ADDONS["not-an-addon"]
