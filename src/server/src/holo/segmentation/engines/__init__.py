"""Base segmentation models, looked up by the API's `model` value. A new model: one package here + one entry."""

from holo.models import SegmentationModel
from holo.segmentation.engines.base import Engine, Segmentation
from holo.segmentation.engines.nv_segment_ct import NVSegmentCT

__all__ = ["ENGINES", "Engine", "Segmentation"]

ENGINES: dict[SegmentationModel, type[Engine]] = {
    SegmentationModel.nv_segment_ct: NVSegmentCT,
}
