import numpy as np

from holo.processing.occlusion import Occlusion


def test_surface_facing_a_narrow_gap_gets_less_light_than_one_facing_open_space():
    """Two 1 mm-voxel slabs 4 mm apart (x 10-29 and 34-53), offset far from the origin: the first slab's face towards the gap
    (x = 30, normal +x) is enclosed, its outer face (x = 10, normal -x) open."""
    labels = np.zeros((70, 40, 40), np.uint8)
    labels[10:30, 5:35, 5:35] = 1
    labels[34:54, 5:35, 5:35] = 2
    affine = np.diag([1.0, 1.0, 1.0, 1.0])
    affine[:3, 3] = [-100.0, 50.0, 300.0]  # far from the origin, as scans are
    occlusion = Occlusion(labels, affine)
    centre = np.array([0.0, 20.0, 20.0]) + affine[:3, 3]

    gap_side, open_side = occlusion(
        np.array([centre + [29.5, 0, 0], centre + [9.5, 0, 0]]), np.array([[1.0, 0, 0], [-1.0, 0, 0]])
    )

    assert open_side > 0.9
    assert gap_side < open_side - 0.3
