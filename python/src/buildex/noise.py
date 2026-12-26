"""Seeded noise over positions, for terrain: the same seed and positions give the same numbers.

    from buildex import noise
    hills = noise.simplex(x, z, scale=200, octaves=5, seed=1)       # about -1 to 1

Every function takes two or three coordinates, numbers or numpy arrays that broadcast together
(np.ogrid gives such axes), and returns a float or an array. scale is the size in blocks of the
largest shapes. It wraps FastNoiseLite."""

_FRACTALS = ("fbm", "ridged")
_VORONOI = {"cell": "CellValue", "edge": "Distance2Sub", "center": "Distance"}


def value(*at, scale, octaves=1, fractal="fbm", seed=0):
    """Random numbers on a grid, blended smoothly: soft blots that keep a hint of the grid."""
    return _smooth("Value", at, scale, octaves, fractal, seed)


def perlin(*at, scale, octaves=1, fractal="fbm", seed=0):
    """Gradient noise on a grid; 0 at every grid corner."""
    return _smooth("Perlin", at, scale, octaves, fractal, seed)


def simplex(*at, scale, octaves=1, fractal="fbm", seed=0):
    """Gradient noise without a visible grid; the usual choice for land.

    With octaves above 1, each one adds shapes half as large and half as strong (fBm).
    fractal="ridged" folds them into sharp crests instead."""
    return _smooth("OpenSimplex2", at, scale, octaves, fractal, seed)


def voronoi(*at, scale, value="cell", seed=0):
    """Cells around scattered points, about scale blocks wide.

    value is what to tell of the cell a position is in: "cell", a random number from -1 to 1 that
    is the same in the whole cell; "edge", 0 at the border to the next cell and larger inward;
    "center", 0 at the cell's point and larger outward. The last two are in units of scale."""
    if value not in _VORONOI:
        raise ValueError(f"value must be one of {', '.join(_VORONOI)}, got {value!r}")
    from pyfastnoiselite import pyfastnoiselite as fast
    noise = _noise("Cellular", seed)
    noise.cellular_distance_function = fast.CellularDistanceFunction.CellularDistanceFunction_Euclidean
    noise.cellular_return_type = getattr(fast.CellularReturnType,
                                         f"CellularReturnType_{_VORONOI[value]}")
    found = _sample(noise, at, scale)
    # The library takes 1 off every distance.
    return found if value == "cell" else found + 1


def _smooth(kind, at, scale, octaves, fractal, seed):
    from pyfastnoiselite import pyfastnoiselite as fast
    if fractal not in _FRACTALS:
        raise ValueError(f"fractal must be one of {', '.join(_FRACTALS)}, got {fractal!r}")
    if type(octaves) is not int or not 1 <= octaves <= 16:
        raise ValueError(f"octaves must be an integer from 1 to 16, got {octaves!r}")
    noise = _noise(kind, seed)
    if octaves > 1 or fractal == "ridged":
        noise.fractal_type = (fast.FractalType.FractalType_FBm if fractal == "fbm"
                              else fast.FractalType.FractalType_Ridged)
        noise.fractal_octaves = octaves
    return _sample(noise, at, scale)


def _noise(kind, seed):
    from pyfastnoiselite import pyfastnoiselite as fast
    if type(seed) is not int:
        raise TypeError(f"seed must be an integer, got {type(seed).__name__}")
    noise = fast.FastNoiseLite((seed + (1 << 31)) % (1 << 32) - (1 << 31))
    noise.noise_type = getattr(fast.NoiseType, f"NoiseType_{kind}")
    noise.frequency = 1.0
    return noise


def _sample(noise, at, scale):
    import numpy as np
    if len(at) not in (2, 3):
        raise TypeError(f"noise takes two or three coordinates, got {len(at)}")
    if not scale > 0:
        raise ValueError(f"scale must be above 0, got {scale!r}")
    axes = np.broadcast_arrays(*(np.asarray(axis, float) / scale for axis in at))
    found = noise.gen_from_coords(np.stack([axis.ravel() for axis in axes]).astype(np.float32))
    return float(found[0]) if not axes[0].ndim else found.reshape(axes[0].shape)


__all__ = ["value", "perlin", "simplex", "voronoi"]
