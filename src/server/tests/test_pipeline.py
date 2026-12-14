import numpy as np
import SimpleITK as sitk

from holo.jobs import pipeline
from holo.segmentation import labels

LIVER, VESSEL, SPLEEN = (labels.id_of(n) for n in ("liver", "hepatic vessel", "spleen"))


def image(array_xyz, spacing):
    out = sitk.GetImageFromArray(array_xyz.transpose(2, 1, 0).astype(np.uint16))
    out.SetSpacing(spacing)
    return out


def test_thick_slices_mesh_from_the_model_grid_except_addon_labels(tmp_path, monkeypatch):
    """Base labels come from the finer model grid, add-on labels from the CT grid (the only one that has them), and
    labels the final map no longer has are not meshed."""
    ct = np.zeros((40, 40, 8), np.uint16)  # 1 x 1 x 5 mm: x 0-40, z 0-40
    ct[2:12, 2:12, 1:3] = LIVER
    ct[2:12, 25:35, 1:3] = VESSEL
    model = np.zeros((27, 27, 27), np.uint16)  # 1.5 mm, same origin: x 0-40, z 0-40
    model[16:24, 2:8, 16:24] = LIVER  # elsewhere than on the CT grid: x 24-36
    model[16:24, 16:24, 16:24] = VESSEL
    model[2:6, 2:6, 2:6] = SPLEEN  # removed by post-processing on the CT grid
    meshed = {}
    monkeypatch.setattr(
        pipeline, "export_mesh_variants", lambda meshes, folder, occlusion=None: meshed.update(meshes) or {}
    )

    pipeline._mesh(image(ct, (1.0, 1.0, 5.0)), tmp_path, image(model, (1.5, 1.5, 1.5)), from_ct={VESSEL})

    assert set(meshed) == {LIVER, VESSEL}
    # RAS flips x: the liver sits at x -24..-36 (model grid), the vessel's y at -25..-35 (CT grid)
    assert -36 < meshed[LIVER].centroid[0] < -24
    assert -35 < meshed[VESSEL].centroid[1] < -25 and -12 < meshed[VESSEL].centroid[0] < -2


def test_organs_split_by_structure_add_ons_mesh_from_the_ct_grid():
    from holo.segmentation.addons import HeadGlandsAddOn, HeartChambersAddOn, LiverAddOn

    split = pipeline._split_organs([HeartChambersAddOn(), LiverAddOn(), HeadGlandsAddOn()])
    assert split == {labels.id_of(n) for n in ("heart", "skull", "left eye", "right eye")}  # not the liver


def test_vessels_are_meshed_as_thin(tmp_path, monkeypatch):
    ct = np.zeros((20, 20, 20), np.uint16)
    ct[2:8, 2:8, 2:8] = LIVER
    ct[12:18, 12:18, 12:18] = VESSEL
    calls = []
    monkeypatch.setattr(pipeline, "mesh_labels", lambda data, affine, only=None, thin=(): calls.append(set(thin)) or {})
    monkeypatch.setattr(pipeline, "export_mesh_variants", lambda meshes, folder, occlusion=None: {})

    pipeline._mesh(image(ct, (1.0, 1.0, 1.0)), tmp_path)

    assert calls == [{VESSEL}]
