"""Base segmentation models, looked up by the API's `model` value. A new model: one package here + one entry."""

from models import SegmentationModel
from segmentation.engines.base import Engine
from segmentation.engines.nv_segment_ct import NVSegmentCT

__all__ = ["ENGINES", "Engine"]

ENGINES: dict[SegmentationModel, type[Engine]] = {
    SegmentationModel.nv_segment_ct: NVSegmentCT,
}
