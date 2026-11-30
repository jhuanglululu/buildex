"""`buildex capture` against the fake plugin: downloads, the section store and its pruning."""
import json

from buildex.cli import main

# Sections x 0..1, y 3..4, z 0..1 (8 sections); B shares x=1 with A and adds x=2.
BOX_A = ["--box", "8", "60", "8", "23", "70", "23"]
BOX_B = ["--box", "24", "60", "8", "39", "70", "23"]


def _distinct_sections(plugin):
    """Give every section of both boxes its own content, so each has its own hash."""
    for sx in range(3):
        for sy in (3, 4):
            for sz in range(2):
                plugin.world[(sx * 16, sy * 16, sz * 16)] = f"minecraft:marker_{sx}_{sy}_{sz}"


def _stored(tmp_path):
    return sorted(path.name for path in (tmp_path / ".buildex" / "sections").glob("*/*"))


def _manifest(tmp_path, name):
    return json.loads((tmp_path / ".buildex" / "captures" / f"{name}.json").read_text())


def test_repeat_capture_downloads_only_changed_sections(plugin, capsys, tmp_path):
    _distinct_sections(plugin)
    plugin.entities = [{"type": "minecraft:armor_stand"}]
    assert main(["capture", "before", *BOX_A]) == 0
    assert capsys.readouterr().out.splitlines() == ["before  main  16x11x16  8 sections (8 new)"]
    manifest = _manifest(tmp_path, "before")
    assert set(manifest) == {"name", "world", "branch", "box", "captured_at", "minecraft_version",
                             "sections", "states", "entities"}
    assert (manifest["name"], manifest["box"]) == ("before", [8, 60, 8, 23, 70, 23])
    assert len(_stored(tmp_path)) == 9                  # 8 sections and the entities file
    assert manifest["entities"] in _stored(tmp_path)

    assert main(["capture", "again", *BOX_A]) == 0
    assert capsys.readouterr().out.splitlines() == ["again  main  16x11x16  8 sections (0 new)"]
    assert plugin.ops("capture")[1]["have"]             # the stored hashes were offered

    plugin.world[(20, 66, 10)] = "minecraft:stone"
    assert main(["capture", "after", *BOX_A]) == 0
    assert capsys.readouterr().out.splitlines() == ["after  main  16x11x16  8 sections (1 new)"]
    assert len(_stored(tmp_path)) == 10


def test_replace_and_remove_free_only_unlisted_sections(plugin, capsys, tmp_path):
    _distinct_sections(plugin)
    assert main(["capture", "a", *BOX_A]) == 0
    assert main(["capture", "b", *BOX_B]) == 0
    assert capsys.readouterr().out.splitlines()[1] == "b  main  16x11x16  8 sections (4 new)"
    assert len(_stored(tmp_path)) == 12

    # Replacing b after one of its own sections changed frees that section's old file.
    plugin.world[(40, 50, 0)] = "minecraft:stone"       # outside both boxes: nothing changes
    plugin.world[(36, 66, 10)] = "minecraft:stone"      # section (2, 4, 0), only in b
    assert main(["capture", "b", *BOX_B]) == 0
    assert len(_stored(tmp_path)) == 12

    assert main(["capture", "remove", "a"]) == 0
    assert capsys.readouterr().out.splitlines()[-2:] == ["a removed", "4 sections freed"]
    assert sorted(entry["hash"] for entry in _manifest(tmp_path, "b")["sections"]) == _stored(tmp_path)


def test_corrupted_frame_leaves_no_manifest_and_keeps_the_old_capture(plugin, capsys, tmp_path):
    _distinct_sections(plugin)
    assert main(["capture", "a", *BOX_A]) == 0
    before = _manifest(tmp_path, "a")
    stored = _stored(tmp_path)

    plugin.world[(20, 66, 10)] = "minecraft:stone"
    plugin.corrupt_next_capture = True
    assert main(["capture", "a", *BOX_A]) == 1
    assert "hash" in capsys.readouterr().err
    assert _manifest(tmp_path, "a") == before
    assert _stored(tmp_path) == stored

    plugin.world[(5, 66, 5)] = "minecraft:stone"        # so the capture sends a frame
    plugin.corrupt_next_capture = True
    assert main(["capture", "fresh", *BOX_A]) == 1
    assert not (tmp_path / ".buildex" / "captures" / "fresh.json").exists()
    assert _stored(tmp_path) == stored


def test_list_shows_captures_newest_first(plugin, capsys, tokyo):
    assert main(["capture", "list"]) == 0
    assert capsys.readouterr().out.splitlines() == ["no captures"]
    assert main(["capture", "before", *BOX_A]) == 0
    assert main(["capture", "wide", "--box", "0", "64", "0", "40", "64", "0"]) == 0
    capsys.readouterr()
    assert main(["capture", "list"]) == 0
    assert capsys.readouterr().out.splitlines() == [
        "wide    main  box 0 64 0 .. 40 64 0   3 sections  2026-11-16 16:02",
        "before  main  box 8 60 8 .. 23 70 23  8 sections  2026-11-16 16:01",
    ]


def test_batch_remove_checks_every_name_first_and_prunes_once(plugin, capsys, tmp_path):
    _distinct_sections(plugin)
    for name, box in (("tower-a", BOX_A), ("tower-b", BOX_B), ("keep", BOX_B)):
        assert main(["capture", name, *box]) == 0
    capsys.readouterr()

    assert main(["capture", "remove", "tower-*", "zz"]) == 1
    assert capsys.readouterr().err.splitlines() == [
        "error: No capture is named 'zz'; captures: keep, tower-a, tower-b.", "nothing removed"]
    assert len(_stored(tmp_path)) == 12

    assert main(["capture", "remove", "tower-*"]) == 0
    assert capsys.readouterr().out.splitlines() == [
        "tower-a removed", "tower-b removed", "4 sections freed"]
    assert sorted(entry["hash"] for entry in _manifest(tmp_path, "keep")["sections"]) == _stored(tmp_path)

    assert main(["capture", "remove", "--all"]) == 0
    assert capsys.readouterr().out.splitlines() == ["keep removed", "8 sections freed"]
    assert main(["capture", "remove", "--all"]) == 0
    assert capsys.readouterr().out.splitlines() == ["no captures"]
