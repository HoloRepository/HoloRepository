"""Bake each tissue's procedural material into seamless maps. Runs inside Blender (tools/make_textures.py starts it):

    blender -b --factory-startup -P tools/bake_textures.py -- OUT_DIR [SIZE] [tissue ...]

Writes OUT_DIR/<tissue>.npz with float32 SIZE x SIZE arrays: `albedo` (x 3, display sRGB 0-1), `height` (0-1, for the
normal and cavity maps) and `gloss` (0-1, where the surface is wetter). make_textures.py finishes them into JPGs.

Every pattern is sampled on a torus in 4D noise space (u and v each walk a full circle), so the maps tile with no seam
and no cross-fading. Scales are in features per tile; `aniso` stretches features along u (texture horizontal, which the
viewer runs head to foot on the side faces: muscle fibres, vessels and nerves follow it).
"""

import math
import random
import sys
from pathlib import Path

import bpy
import numpy as np

TAU = 2 * math.pi
Colour = tuple[float, float, float]


class Graph:
    """A material's node tree, with helpers that return output sockets. Numbers and tuples stand in for sockets."""

    def __init__(self, name: str, size: int) -> None:
        self.size = size
        self.material = bpy.data.materials.new(name)
        if self.material.node_tree is None:
            self.material.use_nodes = True
        self.tree = self.material.node_tree
        self.tree.nodes.clear()
        coords = self.node("ShaderNodeTexCoord")
        uv = self.node("ShaderNodeSeparateXYZ", coords.outputs["UV"])
        self.angle = {}
        for axis, socket in (("u", uv.outputs[0]), ("v", uv.outputs[1])):
            turn = self.math("MULTIPLY", socket, TAU)
            self.angle[axis] = (self.math("COSINE", turn), self.math("SINE", turn))
        self.output = self.node("ShaderNodeOutputMaterial")
        self.emission = self.node("ShaderNodeEmission")
        self.tree.links.new(self.emission.outputs[0], self.output.inputs["Surface"])

    def node(self, kind: str, *inputs, **props):
        node = self.tree.nodes.new(kind)
        for key, value in props.items():
            setattr(node, key, value)
        for socket, value in zip(node.inputs, inputs):
            if value is not None:
                self.set(socket, value)
        return node

    def set(self, socket, value) -> None:
        if isinstance(value, (int, float)):
            socket.default_value = value
        elif isinstance(value, tuple):
            socket.default_value = (*value, 1.0) if socket.type == "RGBA" and len(value) == 3 else value
        else:
            self.tree.links.new(value, socket)

    def math(self, op: str, a, b=None, c=None, clamp: bool = False):
        return self.node("ShaderNodeMath", a, b, c, operation=op, use_clamp=clamp).outputs[0]

    def add(self, *terms):
        total = terms[0]
        for term in terms[1:]:
            total = self.math("ADD", total, term)
        return total

    def mul(self, a, b):
        return self.math("MULTIPLY", a, b)

    def torus(self, aniso: tuple[float, float], seed: int, warp=None):
        """4D point (vector, w) for this pixel; one tile = one turn around each circle."""
        rng = random.Random(seed)
        offset = [rng.uniform(-50, 50) for _ in range(4)]
        (cu, su), (cv, sv) = self.angle["u"], self.angle["v"]
        ru, rv = aniso[0] / TAU, aniso[1] / TAU
        combine = self.node(
            "ShaderNodeCombineXYZ",
            self.math("MULTIPLY_ADD", cu, ru, offset[0]),
            self.math("MULTIPLY_ADD", su, ru, offset[1]),
            self.math("MULTIPLY_ADD", cv, rv, offset[2]),
        )
        vector = combine.outputs[0]
        if warp is not None:
            vector = self.node("ShaderNodeVectorMath", vector, warp, operation="ADD").outputs[0]
        return vector, self.math("MULTIPLY_ADD", sv, rv, offset[3])

    def noise(self, scale, detail=3.0, rough=0.5, lacunarity=2.0, distortion=0.0, aniso=(1.0, 1.0), seed=0,
              warp=None, kind="FBM", colour=False):  # fmt: skip
        """Smooth noise, about 0-1 around 0.5 (`colour`: a 3D noise vector, for warping)."""
        vector, w = self.torus(aniso, seed, warp)
        node = self.node(
            "ShaderNodeTexNoise", vector, w, scale, detail, rough, lacunarity, None, None, distortion,
            noise_dimensions="4D", noise_type=kind, normalize=True,
        )  # fmt: skip
        return node.outputs["Color" if colour else "Factor"]

    def warp(self, scale, amount, seed, detail=2.0, aniso=(1.0, 1.0)):
        """A smooth offset field to bend other patterns with (`amount` in noise-space units)."""
        colour = self.noise(scale, detail, 0.5, seed=seed, aniso=aniso, colour=True)
        centred = self.node("ShaderNodeVectorMath", colour, (0.5, 0.5, 0.5), operation="SUBTRACT").outputs[0]
        return self.node("ShaderNodeVectorMath", centred, None, None, amount, operation="SCALE").outputs[0]

    def voronoi(self, scale, feature="F1", aniso=(1.0, 1.0), seed=0, warp=None, randomness=1.0, smoothness=0.0,
                output="Distance"):  # fmt: skip
        vector, w = self.torus(aniso, seed, warp)
        node = self.node(
            "ShaderNodeTexVoronoi", vector, w, scale, None, None, None, smoothness, None, randomness,
            voronoi_dimensions="4D", feature=feature,
        )  # fmt: skip
        return node.outputs[output]

    def smooth(self, value, lo, hi):
        """0 below `lo`, 1 above `hi`, smoothstep between (or reversed when lo > hi)."""
        a, b, flip = (lo, hi, False) if lo < hi else (hi, lo, True)
        node = self.node("ShaderNodeMapRange", value, a, b, 1.0 if flip else 0.0, 0.0 if flip else 1.0)
        node.interpolation_type = "SMOOTHSTEP"
        node.clamp = True
        return node.outputs[0]

    def ridge(self, field, width, level=0.5):
        """1 on the field's `level` line, fading to 0 at `width` away: meandering lines, e.g. vessels."""
        return self.smooth(self.math("ABSOLUTE", self.math("SUBTRACT", field, level)), width, width * 0.3)

    def ramp(self, value, stops: list[tuple[float, Colour]]):
        node = self.node("ShaderNodeValToRGB", value)
        elements = node.color_ramp.elements
        while len(elements) < len(stops):
            elements.new(0.5)
        for element, (position, colour) in zip(elements, stops):
            element.position = position
            element.color = (*colour, 1.0)
        return node.outputs["Color"]

    def mix(self, a, b, factor, blend="MIX"):
        """Colours: `a` towards `b` by `factor`."""
        node = self.node("ShaderNodeMix", data_type="RGBA", blend_type=blend, clamp_factor=True)
        self.set(node.inputs[0], factor)
        self.set(node.inputs[6], a)
        self.set(node.inputs[7], b)
        return node.outputs[2]

    def lerp(self, a, b, factor):
        """Numbers: `a` towards `b` by `factor`."""
        return self.math("ADD", a, self.mul(self.math("SUBTRACT", b, a), factor))

    def image(self, channels: np.ndarray):
        """A float map (H x W x up to 3, row 0 at the top) as a repeating image texture; returns its R, G, B sockets."""
        size = channels.shape[0]
        rgba = np.ones((size, size, 4), np.float32)
        rgba[..., : channels.shape[2]] = channels
        image = bpy.data.images.new(f"map{len(bpy.data.images)}", size, size, float_buffer=True, is_data=True)
        image.pixels.foreach_set(rgba[::-1].ravel())
        coords = self.node("ShaderNodeTexCoord")
        node = self.node("ShaderNodeTexImage", coords.outputs["UV"], image=image, interpolation="Linear")
        split = self.node("ShaderNodeSeparateColor", node.outputs["Color"])
        return tuple(split.outputs)

    def vessels(self, seed: int, **tree):
        """Arteries and their companion veins (two sockets, 0-1 masks); see `vessel_tree`."""
        arteries, veins, _ = self.image(vessel_tree(self.size, seed, **tree))
        return arteries, veins


def vessel_tree(size: int, seed: int, trunks: int = 4, width: float = 0.012, step: float = 0.008, wander: float = 0.05,
                fork: float = 0.03, taper: float = 0.99, min_width: float = 0.0025, companion: bool = True,
                axis: float = 0.015) -> np.ndarray:  # fmt: skip
    """Branching vessels drawn on a seamless tile: size x size x 2 (artery, vein masks, 0-1).

    Each trunk starts at a random point and walks in small steps, its heading drifting smoothly (`wander`), slightly
    pulled towards the texture's vertical (`axis`), getting thinner (`taper`) and forking now and then (`fork`, per
    step) into two thinner branches at 25-50 degrees, until it is thinner than `min_width`. Lengths and widths are
    fractions of the tile (radius). With `companion`, a vein runs alongside every artery, a little wider.
    """
    rng = np.random.default_rng(seed)
    segments: list[tuple[float, float, float, float, float, float]] = []  # x0 y0 x1 y1 radius side(0 artery/1 vein)
    side = math.ceil(math.sqrt(trunks))
    cells = rng.permutation(side * side)[:trunks]  # trunks start spread out: one per cell of a jittered grid
    walkers = [((c % side + rng.random()) / side, (c // side + rng.random()) / side, rng.uniform(0, TAU),
                width * rng.uniform(0.8, 1.2)) for c in cells]  # fmt: skip
    while walkers:
        x, y, heading, radius = walkers.pop()
        turn = 0.0
        while radius > min_width:
            turn = 0.7 * turn + rng.normal(0, wander)
            heading += turn - axis * math.sin(2 * (heading - math.pi / 2)) * 0.5  # nudge towards vertical
            nx, ny = x + step * math.cos(heading), y + step * math.sin(heading)
            segments.append((x, y, nx, ny, radius, 0))
            if companion:
                ox, oy = -math.sin(heading) * radius * 2.4, math.cos(heading) * radius * 2.4
                segments.append((x + ox, y + oy, nx + ox, ny + oy, radius * 1.2, 1))
            x, y, radius = nx, ny, radius * taper
            if rng.random() < fork:
                spread = rng.uniform(0.5, 1.1)
                walkers.append((x, y, heading + spread * rng.choice((-1, 1)), radius * rng.uniform(0.6, 0.8)))
                radius *= 0.85
    canvas = np.zeros((2, 3 * size, 3 * size), np.float32)  # the tile in the middle of 3 x 3, folded back after
    for x0, y0, x1, y1, radius, side in segments:
        p0 = np.array([x0 % 1.0, y0 % 1.0]) * size + size
        p1 = p0 + (np.array([x1 - x0, y1 - y0]) * size)
        r = radius * size
        lo = np.floor(np.minimum(p0, p1) - r - 1).astype(int)
        hi = np.ceil(np.maximum(p0, p1) + r + 1).astype(int)
        xs, ys = np.meshgrid(np.arange(lo[0], hi[0]) + 0.5, np.arange(lo[1], hi[1]) + 0.5)
        d = p1 - p0
        t = np.clip(((xs - p0[0]) * d[0] + (ys - p0[1]) * d[1]) / max(d @ d, 1e-9), 0, 1)
        dist = np.hypot(xs - p0[0] - t * d[0], ys - p0[1] - t * d[1])
        value = np.clip((r - dist) / max(min(r, 1.5), 0.5) + 0.5, 0, 1)  # anti-aliased edge
        value *= min((radius / (side * 0.2 + 1) - min_width) / (2 * min_width), 1.0) ** 0.5  # thinnest ends fade out
        region = canvas[int(side), lo[1] : hi[1], lo[0] : hi[0]]
        np.maximum(region, value, out=region)
    folded = canvas.reshape(2, 3, size, 3, size).max(axis=(1, 3))
    return folded.transpose(1, 2, 0)


def grain(g: Graph, scale, seed, amount):
    """Fine mottling multiplier around 1 for colour, so no area is perfectly flat."""
    return g.add(1.0 - amount, g.mul(g.noise(scale, 4.0, 0.6, seed=seed), 2 * amount))


def darken(g: Graph, colour, amount):
    """Colour times `amount` (a socket or number, 1 = unchanged)."""
    node = g.node("ShaderNodeMix", data_type="RGBA", blend_type="MULTIPLY", clamp_factor=True)
    g.set(node.inputs[0], 1.0)
    g.set(node.inputs[6], colour)
    grey = g.node("ShaderNodeCombineColor", amount, amount, amount).outputs[0]
    g.set(node.inputs[7], grey)
    return node.outputs[2]


# --- recipes: each returns (albedo colour, height 0-1, gloss 0-1) -------------------------------------------------


def serosa(g: Graph, base: Colour, light: Colour, dark: Colour, seed: int, trunks=4, vessel_width=0.011,
           artery=(0.66, 0.24, 0.22), vein=(0.42, 0.33, 0.46), vessel_strength=0.6, fat=0.0):  # fmt: skip
    """Smooth wet membrane over an organ (gut, bladder): mottled, with a fine red and blue vessel network on top."""
    blotch = g.noise(2.0, 3.0, 0.55, seed=seed)
    colour = g.ramp(blotch, [(0.3, dark), (0.5, base), (0.72, light)])
    colour = darken(g, colour, grain(g, 24.0, seed + 5, 0.06))
    if fat:
        patches = g.smooth(g.noise(1.6, 3.0, 0.55, seed=seed + 40, warp=g.warp(1.0, 0.3, seed + 41)), 0.62 - fat, 0.7)
        colour = g.mix(colour, (0.88, 0.76, 0.56), g.mul(patches, 0.5))
    arteries, veins = g.vessels(seed + 10, trunks=trunks, width=vessel_width)
    colour = g.mix(colour, vein, g.mul(veins, vessel_strength * 0.85))
    colour = g.mix(colour, artery, g.mul(arteries, vessel_strength))
    bumps = g.noise(10.0, 4.0, 0.55, seed=seed + 30)
    height = g.add(g.mul(bumps, 0.35), g.mul(g.math("MAXIMUM", arteries, veins), 0.1), g.mul(blotch, 0.25))
    gloss = g.add(0.55, g.mul(g.noise(3.0, 2.0, seed=seed + 31), 0.45))
    return colour, height, gloss


def gut(g: Graph):
    return serosa(g, (0.80, 0.58, 0.52), (0.87, 0.68, 0.61), (0.70, 0.46, 0.43), 100, 5, 0.011, fat=0.06)


def bladder(g: Graph):
    return serosa(g, (0.86, 0.70, 0.66), (0.92, 0.80, 0.76), (0.76, 0.58, 0.56), 200, 4, 0.008, vessel_strength=0.5)


def lung(g: Graph):
    """Pink pleura: soft mottling with purple blotches, faint irregular lobule outlines, and dark (anthracotic) pigment
    gathered along some of the outlines and in sparse specks."""
    s = 300
    bend = g.warp(2.0, 0.18, s)
    lobules = g.voronoi(7.0, "DISTANCE_TO_EDGE", seed=s + 1, warp=bend, randomness=0.9)
    outline = g.smooth(lobules, 0.035, 0.008)
    patchy = g.smooth(g.noise(2.5, 2.0, seed=s + 8), 0.4, 0.65)  # outlines show in places only
    blotch = g.noise(1.6, 4.0, 0.6, seed=s + 2)
    colour = g.ramp(blotch, [(0.25, (0.60, 0.34, 0.42)), (0.48, (0.80, 0.50, 0.52)), (0.72, (0.90, 0.64, 0.62))])
    colour = darken(g, colour, grain(g, 30.0, s + 3, 0.08))
    colour = g.mix(colour, (0.70, 0.44, 0.48), g.mul(outline, g.mul(patchy, 0.18)))
    dots = g.smooth(g.noise(90.0, 1.0, seed=s + 10), 0.55, 0.7)
    pigment = g.mul(g.mul(outline, dots), g.smooth(g.noise(6.0, 2.0, seed=s + 9), 0.55, 0.7))
    specks = g.smooth(g.noise(45.0, 2.0, 0.5, seed=s + 4), 0.7, 0.8)
    specks = g.mul(specks, g.smooth(g.noise(3.0, 1.0, seed=s + 5), 0.55, 0.7))
    colour = g.mix(colour, (0.28, 0.24, 0.27), g.math("MAXIMUM", g.mul(pigment, 0.7), g.mul(specks, 0.7)))
    cells = g.voronoi(7.0, "SMOOTH_F1", seed=s + 1, warp=bend, smoothness=0.8)
    height = g.add(g.mul(g.math("SUBTRACT", 1.0, cells), 0.3), g.mul(g.noise(40.0, 3.0, seed=s + 6), 0.25),
                   g.mul(outline, -0.04), g.mul(blotch, 0.2), 0.2)  # fmt: skip
    gloss = g.add(0.5, g.mul(g.noise(2.5, 2.0, seed=s + 7), 0.4))
    return colour, height, gloss


def heart(g: Graph):
    """Myocardium under epicardium: marbled dark reds and purples, streaks of pale epicardial fat, coronary vessels."""
    s = 400
    bend = g.warp(1.5, 0.3, s, aniso=(1.0, 0.7))
    marble = g.noise(2.5, 6.0, 0.65, seed=s + 1, warp=bend, aniso=(0.6, 1.0))
    colour = g.ramp(marble, [(0.25, (0.26, 0.05, 0.09)), (0.42, (0.40, 0.09, 0.12)), (0.58, (0.55, 0.17, 0.17)),
                             (0.75, (0.66, 0.30, 0.27))])  # fmt: skip
    colour = darken(g, colour, grain(g, 35.0, s + 2, 0.1))
    fat = g.smooth(g.noise(1.4, 5.0, 0.65, seed=s + 3, warp=bend, aniso=(0.45, 1.0)), 0.6, 0.7)
    fat_colour = g.ramp(g.noise(10.0, 3.0, seed=s + 4), [(0.3, (0.76, 0.62, 0.44)), (0.7, (0.88, 0.78, 0.58))])
    colour = g.mix(colour, fat_colour, g.mul(fat, 0.7))
    coronary = g.math("MAXIMUM", *g.vessels(s + 10, trunks=3, width=0.01))
    colour = g.mix(colour, (0.36, 0.06, 0.08), g.mul(coronary, 0.85))
    fibres = g.noise(28.0, 3.0, 0.5, seed=s + 5, aniso=(0.25, 1.0))
    height = g.add(g.mul(fibres, 0.25), g.mul(fat, 0.3), g.mul(coronary, 0.15), g.mul(marble, 0.2))
    gloss = g.add(0.6, g.mul(fat, -0.2), g.mul(g.noise(3.0, 2.0, seed=s + 6), 0.35))
    return colour, height, gloss


def solid_organ(g: Graph, dark: Colour, base: Colour, light: Colour, seed: int, lobule_scale=26.0, lobule=0.35,
                capillaries=0.0):  # fmt: skip
    """Smooth capsule over a solid organ (liver, spleen, kidney): broad mottling and a faint fine lobular grain."""
    blotch = g.noise(1.6, 4.0, 0.55, seed=seed)
    colour = g.ramp(blotch, [(0.3, dark), (0.5, base), (0.72, light)])
    cells = g.voronoi(lobule_scale, "DISTANCE_TO_EDGE", seed=seed + 1, warp=g.warp(4.0, 0.02, seed + 2))
    edge = g.mul(g.smooth(cells, 0.06, 0.0), g.smooth(g.noise(3.0, 2.0, seed=seed + 6), 0.35, 0.65))
    colour = darken(g, colour, g.add(1.0, g.mul(edge, -lobule * 0.3)))
    colour = darken(g, colour, grain(g, 40.0, seed + 3, 0.06))
    if capillaries:
        fine = g.vessels(seed + 10, trunks=6, width=0.005, companion=False)[0]
        colour = g.mix(colour, (dark[0] * 0.8, dark[1] * 0.6, dark[2] * 0.7), g.mul(fine, capillaries))
    height = g.add(g.mul(edge, -0.04), g.mul(g.noise(60.0, 3.0, seed=seed + 4), 0.2), g.mul(blotch, 0.3), 0.3)
    gloss = g.add(0.7, g.mul(g.noise(2.0, 2.0, seed=seed + 5), 0.3))
    return colour, height, gloss


def liver(g: Graph):
    return solid_organ(g, (0.36, 0.11, 0.09), (0.48, 0.17, 0.13), (0.58, 0.25, 0.19), 500, 40.0, 0.35)


def spleen(g: Graph):
    return solid_organ(g, (0.30, 0.09, 0.15), (0.44, 0.15, 0.22), (0.54, 0.24, 0.30), 600, 22.0, 0.2, 0.3)


def kidney(g: Graph):
    return solid_organ(g, (0.40, 0.14, 0.11), (0.52, 0.20, 0.15), (0.62, 0.28, 0.21), 700, 30.0, 0.15, 0.4)


def thyroid(g: Graph):
    return solid_organ(g, (0.40, 0.13, 0.11), (0.54, 0.22, 0.17), (0.64, 0.30, 0.24), 800, 16.0, 0.4)


def prostate(g: Graph):
    return solid_organ(g, (0.62, 0.42, 0.36), (0.76, 0.55, 0.48), (0.84, 0.66, 0.58), 900, 14.0, 0.25, 0.3)


def gallbladder(g: Graph):
    """Thin translucent wall over bile: olive to blue-green, smooth and glossy, a few vessels."""
    s = 1000
    blotch = g.noise(1.5, 3.0, 0.5, seed=s)
    colour = g.ramp(blotch, [(0.3, (0.18, 0.30, 0.20)), (0.55, (0.32, 0.44, 0.26)), (0.75, (0.45, 0.52, 0.32))])
    colour = darken(g, colour, grain(g, 30.0, s + 1, 0.05))
    vessels = g.vessels(s + 10, trunks=3, width=0.008, companion=False)[0]
    colour = g.mix(colour, (0.50, 0.20, 0.18), g.mul(vessels, 0.5))
    height = g.add(g.mul(g.noise(20.0, 3.0, seed=s + 2), 0.3), g.mul(vessels, 0.3), 0.2)
    return colour, height, 0.95


def pancreas(g: Graph):
    """Lobulated gland: rounded tan lobules separated by darker clefts."""
    s = 1100
    bend = g.warp(4.0, 0.05, s)
    lobes = g.voronoi(7.0, "SMOOTH_F1", seed=s + 1, warp=bend, smoothness=0.35)
    clefts = g.smooth(g.voronoi(7.0, "DISTANCE_TO_EDGE", seed=s + 1, warp=bend), 0.09, 0.01)
    small = g.voronoi(22.0, "SMOOTH_F1", seed=s + 2, smoothness=0.3)
    tone = g.noise(2.0, 3.0, seed=s + 3)
    colour = g.ramp(tone, [(0.3, (0.74, 0.55, 0.40)), (0.6, (0.86, 0.70, 0.52)), (0.8, (0.90, 0.78, 0.60))])
    colour = darken(g, colour, g.add(1.0, g.mul(clefts, -0.1), g.mul(lobes, -0.25)))
    colour = darken(g, colour, grain(g, 40.0, s + 4, 0.05))
    height = g.add(g.mul(g.math("SUBTRACT", 1.0, lobes), 0.55), g.mul(g.math("SUBTRACT", 1.0, small), 0.25),
                   g.mul(clefts, -0.2))  # fmt: skip
    return colour, height, g.add(0.3, g.mul(clefts, 0.3))


def adrenal(g: Graph):
    """Golden-yellow cortex in fine folds."""
    s = 1200
    folds = g.noise(9.0, 4.0, 0.55, seed=s, aniso=(0.5, 1.0), warp=g.warp(2.0, 0.2, s + 1))
    colour = g.ramp(folds, [(0.3, (0.62, 0.38, 0.14)), (0.5, (0.82, 0.58, 0.22)), (0.7, (0.92, 0.72, 0.34))])
    colour = darken(g, colour, grain(g, 40.0, s + 2, 0.05))
    return colour, folds, g.add(0.35, g.mul(folds, 0.3))


def muscle(g: Graph):
    """Skeletal muscle under thin fascia: fibre bundles along u, a glassy sheen of fascia in streaks."""
    s = 1300
    bend = g.warp(1.0, 0.08, s, aniso=(0.3, 1.0))
    bundles = g.noise(14.0, 2.0, 0.5, seed=s + 1, aniso=(0.12, 1.0), warp=bend)
    fibres = g.noise(55.0, 3.0, 0.5, seed=s + 2, aniso=(0.08, 1.0), warp=bend)
    tone = g.noise(1.5, 3.0, seed=s + 3)
    colour = g.ramp(tone, [(0.3, (0.42, 0.11, 0.12)), (0.55, (0.56, 0.17, 0.17)), (0.75, (0.64, 0.25, 0.23))])
    colour = darken(g, colour, g.add(0.55, g.mul(bundles, 0.55), g.mul(fibres, 0.2)))
    fascia = g.smooth(g.noise(2.0, 4.0, 0.6, seed=s + 4, aniso=(0.3, 1.0), warp=bend), 0.55, 0.75)
    colour = g.mix(colour, (0.82, 0.70, 0.68), g.mul(fascia, 0.35))
    height = g.add(g.mul(bundles, 0.7), g.mul(fibres, 0.3), g.mul(fascia, 0.1))
    return colour, height, g.add(0.35, g.mul(fascia, 0.6))


def bone(g: Graph):
    """Cortical bone under periosteum: ivory with yellow and faint pink patches, fine pits."""
    s = 1400
    tone = g.noise(2.0, 4.0, 0.55, seed=s)
    colour = g.ramp(tone, [(0.3, (0.80, 0.74, 0.60)), (0.5, (0.88, 0.84, 0.72)), (0.7, (0.93, 0.90, 0.81))])
    pink = g.smooth(g.noise(1.4, 3.0, seed=s + 1), 0.6, 0.75)
    colour = g.mix(colour, (0.86, 0.68, 0.62), g.mul(pink, 0.45))
    pits = g.smooth(g.voronoi(70.0, "F1", seed=s + 2), 0.0, 0.12)
    colour = darken(g, colour, g.add(0.9, g.mul(pits, 0.1)))
    colour = darken(g, colour, grain(g, 50.0, s + 3, 0.05))
    height = g.add(g.mul(pits, 0.3), g.mul(g.noise(12.0, 5.0, 0.55, seed=s + 4), 0.5))
    return colour, height, g.mul(pink, 0.4)


def vessel_wall(g: Graph, dark: Colour, base: Colour, light: Colour, seed: int, vasa=0.35):
    """Vessel wall: lengthwise striations along u and fine vasa vasorum."""
    tone = g.noise(2.0, 3.0, seed=seed)
    streaks = g.noise(18.0, 3.0, 0.5, seed=seed + 1, aniso=(0.08, 1.0))
    colour = g.ramp(tone, [(0.3, dark), (0.5, base), (0.72, light)])
    colour = darken(g, colour, g.add(0.9, g.mul(streaks, 0.2)))
    fine = g.vessels(seed + 10, trunks=6, width=0.005, companion=False)[0]
    colour = g.mix(colour, (dark[0] * 0.7, dark[1] * 0.6, dark[2] * 0.7), g.mul(fine, vasa))
    return colour, g.add(g.mul(streaks, 0.6), g.mul(fine, 0.25)), g.add(0.6, g.mul(tone, 0.3))


def artery(g: Graph):
    return vessel_wall(g, (0.56, 0.16, 0.16), (0.70, 0.24, 0.22), (0.80, 0.36, 0.32), 1500)


def vein(g: Graph):
    return vessel_wall(g, (0.20, 0.17, 0.36), (0.30, 0.26, 0.48), (0.40, 0.34, 0.56), 1600, 0.25)


def nerve(g: Graph):
    """Spinal cord and nerves: cream fascicles along u, faint surface vessels."""
    s = 1700
    fascicles = g.noise(12.0, 3.0, 0.5, seed=s, aniso=(0.07, 1.0), warp=g.warp(1.0, 0.05, s + 1, aniso=(0.3, 1.0)))
    colour = g.ramp(fascicles, [(0.3, (0.78, 0.72, 0.58)), (0.55, (0.90, 0.85, 0.70)), (0.75, (0.95, 0.92, 0.80))])
    fine = g.vessels(s + 10, trunks=4, width=0.006, companion=False)[0]
    colour = g.mix(colour, (0.70, 0.30, 0.28), g.mul(fine, 0.45))
    return colour, g.add(g.mul(fascicles, 0.6), g.mul(fine, 0.2)), 0.45


def brain(g: Graph):
    return serosa(g, (0.84, 0.70, 0.66), (0.90, 0.78, 0.74), (0.72, 0.58, 0.56), 1800, 6, 0.008, vessel_strength=0.55)


def other(g: Graph):
    return serosa(g, (0.76, 0.60, 0.54), (0.84, 0.70, 0.62), (0.64, 0.48, 0.44), 1900, 3, 0.008, vessel_strength=0.3)


RECIPES = {
    "liver": liver, "spleen": spleen, "kidney": kidney, "pancreas": pancreas, "adrenal": adrenal, "thyroid": thyroid,
    "prostate": prostate, "gallbladder": gallbladder, "heart": heart, "muscle": muscle, "bone": bone, "lung": lung,
    "gut": gut, "bladder": bladder, "artery": artery, "vein": vein, "nerve": nerve, "brain": brain, "other": other,
}  # fmt: skip


# --- baking -----------------------------------------------------------------------------------------------------


def setup_scene() -> bpy.types.Object:
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    scene.cycles.samples = 1
    scene.render.bake.margin = 0
    bpy.ops.mesh.primitive_plane_add(size=2)  # UVs 0-1 over the whole plane
    return bpy.context.active_object


def bake(plane, graph: Graph, socket, size: int) -> np.ndarray:
    image = bpy.data.images.new("bake", size, size, float_buffer=True, is_data=True)
    target = graph.node("ShaderNodeTexImage", image=image)
    graph.tree.nodes.active = target
    graph.set(graph.emission.inputs["Color"], socket)
    plane.data.materials.clear()
    plane.data.materials.append(graph.material)
    bpy.ops.object.bake(type="EMIT")
    pixels = np.empty(size * size * 4, np.float32)
    image.pixels.foreach_get(pixels)
    bpy.data.images.remove(image)
    graph.tree.nodes.remove(target)
    # Blender's rows run bottom to top; flip so row 0 is the top of the texture, as image files store it
    return pixels.reshape(size, size, 4)[::-1, :, :3].copy()


def main() -> None:
    args = sys.argv[sys.argv.index("--") + 1 :]
    out = Path(args[0])
    size = int(args[1]) if len(args) > 1 else 1024
    names = args[2:] or list(RECIPES)
    out.mkdir(parents=True, exist_ok=True)
    plane = setup_scene()
    for name in names:
        graph = Graph(name, size)
        colour, height, gloss = RECIPES[name](graph)
        maps = {}
        for key, socket in (("albedo", colour), ("height", height), ("gloss", gloss)):
            if isinstance(socket, (int, float)):
                maps[key] = np.full((size, size), float(socket), np.float32)
                continue
            baked = bake(plane, graph, socket, size)
            maps[key] = baked if key == "albedo" else baked[..., 0]
        np.savez(out / f"{name}.npz", **{k: np.clip(v, 0, 1) for k, v in maps.items()})
        print(f"baked {name}", flush=True)


main()
