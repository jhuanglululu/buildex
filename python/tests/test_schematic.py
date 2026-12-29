"""Sponge schematics: the Python API, files built by hand, and the `buildex schematic` commands."""
import gzip
import struct

import pytest

from buildex import FileError, schematics
from buildex.cli import main

BANNER = "minecraft:red_banner[rotation=4]"
STRIPE = {"patterns": [["minecraft:stripe_top", "white"]]}
WRITABLE = [
    {"x": 10, "y": 64, "z": 5, "state": BANNER, "data": STRIPE},
    {"x": 11, "y": 64, "z": 5, "state": "minecraft:player_head[powered=false,rotation=8]",
     "data": {"texture": "dGV4dHVyZQ==", "player": "Alex"}},
    {"x": 12, "y": 64, "z": 5,
     "state": "minecraft:oak_shelf[facing=north,powered=false,side_chain=unconnected,waterlogged=false]",
     "data": {"items": [{"id": "minecraft:apple", "count": 2,
                         "components": {"minecraft:enchantment_glint_override": True,
                                        "minecraft:dyed_color": 255}},
                        None, {"id": "minecraft:bread", "count": 1}],
              "align_items_to_bottom": True}},
    {"x": 10, "y": 65, "z": 6,
     "state": "minecraft:chiseled_bookshelf[facing=east,slot_0_occupied=false,slot_1_occupied=true,"
              "slot_2_occupied=false,slot_3_occupied=false,slot_4_occupied=false,slot_5_occupied=false]",
     "data": {"items": [None, {"id": "minecraft:book", "count": 1}, None, None, None, None],
              "last_interacted_slot": 1}},
]
PLAIN = [
    {"x": 12, "y": 65, "z": 6,
     "state": "minecraft:oak_stairs[facing=west,half=top,shape=outer_left,waterlogged=false]"},
    {"x": 11, "y": 65, "z": 5, "state": "minecraft:stone"},
]


def test_save_then_load_keeps_states_and_written_data(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    schematics.save("build.schem", WRITABLE + PLAIN)
    records = schematics.load("build.schem")
    assert len(records) == 3 * 2 * 2                    # every cell of the 3x2x2 box
    shifted = [{**r, "x": r["x"] - 10, "y": r["y"] - 64, "z": r["z"] - 5} for r in WRITABLE + PLAIN]
    by_position = {(r["x"], r["y"], r["z"]): r for r in records}
    assert [by_position[(r["x"], r["y"], r["z"])] for r in shifted] == shifted
    air = [r for r in records if r not in shifted]
    assert len(air) == 6 and all(r == {**r, "state": "minecraft:air"} and "data" not in r for r in air)

    with pytest.raises(FileError, match="already exists"):
        schematics.save("build.schem", PLAIN)
    schematics.save("build.schem", PLAIN, overwrite=True)
    assert len(schematics.load("build.schem")) == 2 * 1 * 2     # x 11..12, z 5..6


# Hand-built files ----------------------------------------------------------------------------

def _name(text):
    raw = text.encode()
    return struct.pack(">H", len(raw)) + raw


def _field(tag, name, payload):
    return bytes([tag]) + _name(name) + payload


def _compound(*fields):
    return b"".join(fields) + b"\x00"


def _int(name, n):
    return _field(3, name, struct.pack(">i", n))


def _short(name, n):
    return _field(2, name, struct.pack(">h", n))


def _string(name, text):
    return _field(8, name, _name(text))


def _sponge(version):
    """A 2x1x1 schematic: a banner with one pattern (palette index 129, two varint bytes) and
    stone (index 1), padded to 130 palette entries."""
    names = {f"minecraft:filler_{n}": n for n in range(130)}
    names.pop("minecraft:filler_129")
    names.pop("minecraft:filler_1")
    names["red_banner[rotation=0]"] = 129                # no namespace, as some writers do
    names["minecraft:stone"] = 1
    palette = _field(10, "Palette", _compound(*(_int(state, n) for state, n in names.items())))
    data = bytes([129 & 0x7F | 0x80, 129 >> 7, 1])
    pattern = _field(9, "patterns", bytes([10]) + struct.pack(">i", 1)
                     + _compound(_string("pattern", "stripe_top"), _string("color", "white")))
    position = _field(11, "Pos", struct.pack(">iiii", 3, 0, 0, 0))
    if version == 3:
        entity = _compound(position, _string("Id", "minecraft:banner"), _field(10, "Data", _compound(pattern)))
        entities = _field(9, "BlockEntities", bytes([10]) + struct.pack(">i", 1) + entity)
        blocks = _field(10, "Blocks", _compound(palette, _field(7, "Data", struct.pack(">i", 3) + data),
                                                entities))
        body = _compound(_int("Version", 3), _int("DataVersion", 4189), _short("Width", 2),
                         _short("Height", 1), _short("Length", 1), blocks)
        return gzip.compress(_field(10, "", _compound(_field(10, "Schematic", body))))
    entity = _compound(position, _string("Id", "minecraft:banner"), pattern)
    entities = _field(9, "BlockEntities", bytes([10]) + struct.pack(">i", 1) + entity)
    body = _compound(_int("Version", 2), _int("DataVersion", 3465), _short("Width", 2),
                     _short("Height", 1), _short("Length", 1), _int("PaletteMax", 130), palette,
                     _field(7, "BlockData", struct.pack(">i", 3) + data), entities)
    return gzip.compress(_field(10, "Schematic", body))


@pytest.mark.parametrize("version", [2, 3])
def test_load_reads_sponge_versions_2_and_3(tmp_path, monkeypatch, version):
    monkeypatch.chdir(tmp_path)
    (tmp_path / "gate.schem").write_bytes(_sponge(version))
    assert schematics.load("gate.schem") == [
        {"x": 0, "y": 0, "z": 0, "state": "minecraft:red_banner[rotation=0]", "data": STRIPE},
        {"x": 1, "y": 0, "z": 0, "state": "minecraft:stone"},
    ]


# Commands ----------------------------------------------------------------------------------

def test_place_commits_once_with_absolute_coordinates(plugin, tmp_path, capsys):
    schematics.save("gate.schem", [
        {"x": 0, "y": 0, "z": 0, "state": BANNER, "data": STRIPE},
        {"x": 2, "y": 0, "z": 0, "state": "minecraft:stone"},
    ])
    capsys.readouterr()
    assert main(["schematic", "place", "gate.schem", "--origin", "100", "64", "-20"]) == 0
    assert len(plugin.commits) == 1
    commit = plugin.commits[0]
    assert (commit["kind"], commit["label"], commit["origin"], commit["reads"]) == (
        "schematic", "gate.schem", [100, 64, -20], [])
    cells = {(x, y, z): commit["states"][i] for x, y, z, i in commit["cells"]}
    assert cells == {(100, 64, -20): BANNER, (101, 64, -20): "minecraft:air",
                     (102, 64, -20): "minecraft:stone"}
    assert commit["data"] == {"0": STRIPE}
    assert capsys.readouterr().out.splitlines() == [
        "main cp-1  placed 2  replaced 0  box 100 64 -20 .. 102 64 -20",
        "palette  red_banner 1  stone 1",
    ]
    assert main(["schematic", "place", "gate.schem", "--origin", "100", "64", "-20"]) == 0
    assert capsys.readouterr().out.splitlines() == ["main  nothing changed"]

    assert main(["schematic", "place", "gate.schem", "--origin", "0", "64", "0", "--skip-air"]) == 0
    assert [cell[:3] for cell in plugin.commits[2]["cells"]] == [[0, 64, 0], [2, 64, 0]]


def test_save_reads_the_box_and_refuses_an_existing_file(plugin, tmp_path, capsys):
    plugin.world[(5, 64, 5)] = BANNER
    plugin.block_entities[(5, 64, 5)] = {
        "clientSnbt": '{patterns:[{color:"white",pattern:"minecraft:stripe_top"}]}',
        "powered": False, **STRIPE}
    chest = "minecraft:chest[facing=north,type=single,waterlogged=false]"
    plugin.world[(6, 64, 5)] = chest
    plugin.block_entities[(6, 64, 5)] = {"clientSnbt": "{}", "powered": False,
                                         "animation": {"kind": "chest", "openTarget": False}}
    box = ["--box", "7", "64", "5", "5", "65", "5"]
    assert main(["schematic", "save", "gate.schem", *box]) == 0
    assert main(["schematic", "info", "gate.schem"]) == 0
    assert capsys.readouterr().out.splitlines() == [
        "gate.schem  3x2x1  2 blocks",
        "gate.schem  3x2x1  2 blocks",
        "palette  chest 1  red_banner 1",
    ]
    loaded = {(r["x"], r["y"], r["z"]): r for r in schematics.load("gate.schem")}
    assert loaded[(0, 0, 0)] == {"x": 0, "y": 0, "z": 0, "state": BANNER, "data": STRIPE}
    assert loaded[(1, 0, 0)] == {"x": 1, "y": 0, "z": 0, "state": chest}
    _, _, entities, _ = schematics.read_file("gate.schem")
    assert entities[1] == {}                            # the chest's block entity, from "{}"

    assert main(["schematic", "save", "gate.schem", *box]) == 1
    assert "--overwrite" in capsys.readouterr().err
    assert main(["schematic", "save", "gate.schem", *box, "--overwrite"]) == 0


def test_save_takes_the_region_as_the_worktree_shows_it(plugin):
    plugin.worktrees = {"other"}
    plugin.regions["gate"] = {"name": "gate", "box": [5, 0, 0, 5, 0, 0]}
    plugin.regions["gate+other"] = {"name": "gate+other", "box": [20, 0, 0, 20, 0, 0]}
    assert main(["schematic", "save", "gate.schem", "--region", "gate", "--worktree", "other"]) == 0
    assert plugin.ops("get_sections") == [{"branch": "other", "at": [[1, 0, 0]]}]
