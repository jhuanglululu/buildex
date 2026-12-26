"""Buildex scripting API. Coordinates are integers in the current frame (run origin plus offsets).

Scripts run with `buildex run SCRIPT --origin X Y Z`; their placements are committed as one
checkpoint when the script finishes without an exception."""
from .api import fill, get_block, get_blocks, place_block, place_blocks, world_height
from .blocks import Block, Banner, Head, Shelf, Bookshelf, Sign
from ._region import Box, Volume
from .contexts import offset, region, mask, batch, mirror, symmetry, repeat
from ._update import update
from .transform import shifted, rotated, mirrored
from ._saving import save_layout, save_region
from .errors import (BuildexError, BlockError, RegionError, MaskError, LimitError, FileError,
                     PluginError, LayoutError)
from . import catalog, directions, layout, regions, schematics

__all__ = [
    "get_block", "get_blocks", "place_block", "place_blocks", "fill",
    "world_height",
    "Block", "Banner", "Head", "Shelf", "Bookshelf", "Sign", "Box", "Volume",
    "catalog", "directions", "layout", "regions", "schematics",
    "offset", "region", "mask", "batch", "mirror", "symmetry", "repeat", "update",
    "shifted", "rotated", "mirrored", "save_region", "save_layout",
    "BuildexError", "BlockError", "RegionError", "MaskError", "LimitError", "FileError",
    "PluginError", "LayoutError",
]
