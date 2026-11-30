"""`buildex run` end to end against the fake plugin."""
import uuid

ORIGIN = ["--origin", "100", "64", "-20"]


def test_run_commits_placements_once_with_absolute_coordinates(plugin, run, capsys):
    plugin.world[(103, 64, -20)] = "minecraft:stone"
    # Already stone bricks: committed, but the plugin does not count it as placed.
    plugin.world[(100, 64, -20)] = "minecraft:stone_bricks"
    status = run("""
        from buildex import place_block, get_block, offset, batch, Block

        assert get_block(3, 0, 0).is_("stone")
        place_block(0, 0, 0, "stone_bricks")
        with offset(1, 2, 3):
            place_block(0, 0, 0, Block("oak_fence", north=True))
        assert get_block(0, 0, 0).is_("stone_bricks")
        with batch():
            place_block(0, 1, 0, "glass")
            assert get_block(0, 1, 0).is_air
        assert get_block(0, 1, 0).is_("glass")
        print("hello from the script")
    """, *ORIGIN)
    out = capsys.readouterr().out
    assert status == 0
    assert len(plugin.ops("commit")) == 1
    commit = plugin.commits[0]
    states = commit["states"]
    cells = {(x, y, z): states[i] for x, y, z, i in commit["cells"]}
    assert cells == {
        (100, 64, -20): "minecraft:stone_bricks",
        (101, 66, -17): "minecraft:oak_fence[east=false,north=true,south=false,waterlogged=false,west=false]",
        (100, 65, -20): "minecraft:glass",
    }
    reads = {(x, y, z): states[i] for x, y, z, i in commit["reads"]}
    # The batch read saw the world, not the staged glass; staged reads are not dependencies.
    assert reads == {(103, 64, -20): "minecraft:stone", (100, 65, -20): "minecraft:air"}
    assert (commit["branch"], commit["kind"], commit["label"], commit["origin"]) == (
        "main", "run", "build.py", [100, 64, -20])
    uuid.UUID(commit["request_id"])
    assert out.splitlines() == [
        "hello from the script",
        "main cp-1  placed 2  replaced 0  box 100 65 -20 .. 101 66 -17",
        "palette  glass 1  oak_fence 1",
    ]


def test_world_height_is_in_the_current_frame(plugin, run, capsys):
    plugin.world[(100, -64, -20)] = "minecraft:bedrock"
    status = run("""
        from buildex import world_height, get_blocks, offset

        assert world_height() == (-128, 255), world_height()
        with offset(0, -10, 0):
            assert world_height() == (-118, 265), world_height()
        low, high = world_height()
        assert [r["state"] for r in get_blocks([(0, low, 0), (0, high, 0)])] == [
            "minecraft:bedrock", "minecraft:air"]
    """, *ORIGIN)
    assert status == 0, capsys.readouterr().err


def test_raising_script_commits_nothing(plugin, run, capsys):
    status = run("""
        from buildex import place_block
        place_block(0, 0, 0, "stone")
        raise RuntimeError("roof does not fit")
    """, *ORIGIN)
    err = capsys.readouterr().err
    assert status != 0
    assert plugin.ops("commit") == []
    assert "Traceback" in err and "RuntimeError: roof does not fit" in err and "build.py" in err


def test_arguments_after_double_dash_become_script_argv(plugin, run, capsys):
    status = run("""
        import sys
        print(sys.argv[1:])
    """, *ORIGIN, "--", "--height", "5", "tower")
    assert status == 0
    assert capsys.readouterr().out.splitlines()[0] == "['--height', '5', 'tower']"


def test_update_defaults_and_named_families(plugin, run):
    plugin.world[(101, 64, -20)] = "minecraft:stone"
    plugin.world[(101, 64, -10)] = "minecraft:stone"
    status = run("""
        from buildex import place_block, update
        with update():
            place_block(0, 0, 0, "oak_fence")
        with update(*update.DEFAULT):
            place_block(0, 0, 3, "oak_fence")
            place_block(0, 0, 4, "oak_fence")
        # Naming families replaces the defaults, so fences are left alone.
        with update("stairs"):
            place_block(0, 0, 10, "oak_fence")
    """, *ORIGIN)
    assert status == 0
    commit = plugin.commits[0]
    cells = {(x, y, z): commit["states"][i] for x, y, z, i in commit["cells"]}
    fence = "minecraft:oak_fence[east={},north={},south={},waterlogged=false,west=false]"
    assert cells[(100, 64, -20)] == fence.format("true", "false", "false")
    assert cells[(100, 64, -17)] == fence.format("false", "false", "true")
    assert cells[(100, 64, -16)] == fence.format("false", "true", "false")
    assert cells[(100, 64, -10)] == fence.format("false", "false", "false")


def test_update_in_a_mask_rewrites_placed_blocks_but_not_rejected_world_blocks(plugin, run):
    plugin.world[(100, 64, -21)] = "minecraft:oak_fence"
    status = run("""
        from buildex import place_block, update, mask
        with mask(lambda x, y, z, block: block.is_air), update():
            place_block(0, 0, 0, "oak_fence")
            place_block(0, 0, 1, "oak_fence")
    """, *ORIGIN)
    assert status == 0
    commit = plugin.commits[0]
    cells = {(x, y, z): commit["states"][i] for x, y, z, i in commit["cells"]}
    fence = "minecraft:oak_fence[east=false,north={},south={},waterlogged=false,west=false]"
    # The first fence connects to the second, placed after it, though the mask rejects fences.
    assert cells == {(100, 64, -20): fence.format("true", "true"),
                     (100, 64, -19): fence.format("true", "false")}


def test_plugin_error_surfaces_code_and_message(plugin, run, capsys):
    status = run("""
        from buildex import place_block
        place_block(0, 0, 0, "stone")
    """, *ORIGIN, "--worktree", "roof")
    err = capsys.readouterr().err
    assert status == 1
    assert plugin.ops("commit")[0]["branch"] == "roof"
    assert "error worktree_not_found: No worktree is named 'roof'" in err


def test_second_run_reuses_the_stored_catalog(plugin, run, capsys):
    source = """
        from buildex import place_block
        place_block(0, 0, 0, "stone")
    """
    assert run(source, *ORIGIN) == 0
    capsys.readouterr()
    assert run(source, *ORIGIN) == 0
    haves = [params.get("have") for params in plugin.ops("catalog")]
    assert haves == [None, "0123456789abcdef0123456789abcdef"]
    assert len(plugin.commits) == 2
    # The rerun changed no cell: the plugin made no checkpoint.
    assert capsys.readouterr().out.splitlines() == ["main  nothing changed"]


def test_block_entities_read_from_sections_place_again(plugin, run):
    """Section data carries the plugin's shown fields; writable kinds copy exactly and the rest
    place as plain blocks."""
    shown = {"clientSnbt": "{}", "powered": False}
    blocks = [
        ("minecraft:chest[facing=north,type=single,waterlogged=false]",
         {**shown, "animation": {"kind": "chest", "openTarget": False}}, None),
        ("minecraft:oak_shelf[facing=north,powered=false,side_chain=unconnected,waterlogged=false]",
         {**shown, "shelfItems": {"0": {"count": 1, "componentTypes": []}},
          "items": [{"id": "minecraft:apple", "count": 1}, None, None],
          "align_items_to_bottom": False},
         {"items": [{"id": "minecraft:apple", "count": 1}, None, None],
          "align_items_to_bottom": False}),
        ("minecraft:chiseled_bookshelf[facing=north,slot_0_occupied=true,slot_1_occupied=false,"
         "slot_2_occupied=false,slot_3_occupied=false,slot_4_occupied=false,slot_5_occupied=false]",
         {**shown, "items": [{"id": "minecraft:book", "count": 1}, None, None, None, None, None],
          "last_interacted_slot": 0},
         {"items": [{"id": "minecraft:book", "count": 1}, None, None, None, None, None],
          "last_interacted_slot": 0}),
        ("minecraft:red_banner[rotation=4]",
         {"clientSnbt": '{patterns:[{color:"white",pattern:"minecraft:stripe_top"}]}',
          "powered": False, "patterns": [["minecraft:stripe_top", "white"]]},
         {"patterns": [["minecraft:stripe_top", "white"]]}),
    ]
    for x, (state, data, _) in enumerate(blocks):
        plugin.world[(110 + x, 64, -20)] = state
        plugin.block_entities[(110 + x, 64, -20)] = data
    status = run("""
        from buildex import get_block, place_block
        for x in range(4):
            place_block(x, 1, 0, get_block(x, 0, 0))
    """, "--origin", "110", "64", "-20")
    assert status == 0
    commit = plugin.commits[0]
    placed = {cell[0]: (commit["states"][cell[3]], commit.get("data", {}).get(str(index)))
              for index, cell in enumerate(commit["cells"])}
    assert placed == {110 + x: (state, written) for x, (state, _, written) in enumerate(blocks)}


def test_a_region_keeps_the_frame_it_was_made_in(plugin, run, capsys):
    plugin.world[(112, 65, -15)] = "minecraft:stone"
    status = run("""
        from buildex import Region, RegionError, offset, place_block, region

        room = Region(10, 1, 5, 15, 4, 9)
        with offset(*room.min):
            with region(room):
                place_block(0, 0, 0, "glass")
                try:
                    place_block(10, 1, 5, "glass")
                except RegionError as error:
                    print(error)
            with region(room.floor().shifted(0, 4, 0)):
                place_block(5, 4, 4, "oak_planks")
            print([(b["x"], b["y"], b["z"], b["state"]) for b in room.column(12, 5).blocks()][:2])
            inner = Region(0, 0, 0, 5, 3, 4)
        print(inner == room, room.contains(inner), room.intersection(Region(0, 0, 0, 12, 9, 9)))
    """, *ORIGIN)
    assert status == 0
    assert capsys.readouterr().out.splitlines()[:3] == [
        "place_block(10, 1, 5) is outside region (0, 0, 0)-(5, 3, 4)",
        "[(12, 1, 5, 'minecraft:stone'), (12, 2, 5, 'minecraft:air')]",
        "True True Region(10, 1, 5, 12, 4, 9)",
    ]
    commit = plugin.commits[0]
    cells = {(x, y, z): commit["states"][i] for x, y, z, i in commit["cells"]}
    assert cells == {(110, 65, -15): "minecraft:glass", (115, 69, -11): "minecraft:oak_planks"}
