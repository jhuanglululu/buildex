"""`catalog.query(color=...)` in a run, from the assets' face-colors.json."""
import json

ORIGIN = ["--origin", "0", "64", "0"]
QUERY = """
    from buildex import catalog
    print([e["id"] for e in catalog.query(color=(250, 250, 250), limit=2)])
    print([e["id"] for e in catalog.query(color="#8a6a40", face="up", limit=2)])
    print(round(catalog.query("fence", color=(255, 255, 255), face="up")[0]["score"], 3),
          round(catalog.query("stone", color=(255, 255, 255))[0]["score"], 3), "faces" in catalog.get("glass"))
"""


def _face(color, variation=0.1):
    return {"color": color, "variation": variation}


def test_run_merges_face_colors_for_the_server_version(plugin, run, home, capsys):
    folder = home / "Library" / "Application Support" / "buildex" / "assets" / "26.4.1"
    folder.mkdir(parents=True)
    (folder / "face-colors.json").write_text(json.dumps({"version": 1, "minecraft_version": "26.4.1", "blocks": {
        "minecraft:stone": {"all": _face([0, 0, 0])},
        "minecraft:glass": {"all": _face([220, 235, 240])},
        # Planks are brown on every side; the oak fence only on its sides, pure red on top here.
        "minecraft:oak_planks": {"all": _face([162, 130, 78]), "up": _face([162, 130, 78])},
        "minecraft:oak_fence": {"all": _face([140, 110, 70]), "up": _face([255, 0, 0])},
        "minecraft:not_in_the_catalog": {"all": _face([255, 255, 255])},
    }}))
    assert run(QUERY, *ORIGIN) == 0
    # Scores are Oklab distances. White is (1, 0, 0) and black (0, 0, 0), so white to black is 1.
    # Pure red is (0.628, 0.2249, 0.1258) in Oklab's published examples, so white to red is
    # sqrt(0.372² + 0.2249² + 0.1258²) = 0.453.
    assert capsys.readouterr().out.splitlines()[:3] == [
        # Nearest to near-white: the pale glass, then the lightest of the rest, the planks.
        "['minecraft:glass', 'minecraft:oak_planks']",
        "['minecraft:oak_planks', 'minecraft:oak_fence']",
        "0.453 1.0 True",
    ]


def test_without_face_colors_the_error_says_how_to_make_them(plugin, run, home, capsys):
    assert run(QUERY, *ORIGIN) == 1
    err = capsys.readouterr().err
    assert ("BuildexError: Color search is not available: there are no face colors for Minecraft 26.4.1"
            in err)
    assert "Run `buildex assets extract` with the renderer built" in err
