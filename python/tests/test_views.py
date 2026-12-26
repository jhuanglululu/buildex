"""`buildex view`, and its names in `picture --views` and `tell --tp`."""
import pytest

from buildex.cli import main
from test_picture import _calls, renderer  # noqa: F401  (a fixture)


def test_a_view_is_pictured_and_told_with_the_same_numbers(renderer, plugin, capsys):
    log, _ = renderer
    plugin.script("players", {"total": 1, "items": [
        {"name": "Alex", "eye": [5.5, 71.62, 3.25], "yaw": 180, "pitch": 90, "feet": [5.5, 70, 3.25]}]})
    plugin.script("tell", {"delivered": ["Alex"], "blocked": True, "standing": 65.62})
    capsys.readouterr()
    # From the eye the point is one block south and one down: yaw 0, pitch 45.
    assert main(["view", "put", "hall", "--eye", "10", "70", "-5", "--look-at", "10", "69", "-4",
                 "--fov", "80"]) == 0
    assert main(["view", "put", "here", "--from-player", "alex"]) == 0
    assert main(["picture", "before", "--views", "top,hall,here", "--no-skins"]) == 0
    call = _calls(log)[-1]
    assert call[call.index("--views") + 1] == "top"
    first = call.index("--pose")
    second = call.index("--pose", first + 1)
    assert call[first + 1:first + 5] == ["hall", "10", "70", "-5"]
    # The point looked at is one block from the eye.
    assert [float(n) for n in call[first + 5:first + 9]] == pytest.approx(
        [10, 70 - 0.5 ** 0.5, -5 + 0.5 ** 0.5, 80], abs=1e-3)
    assert call[second + 1:second + 5] == ["here", "5.5", "71.62", "3.25"]

    assert main(["tell", "the hall", "--tp", "hall"]) == 0
    assert plugin.ops("tell")[-1]["teleport"] == {"eye": [10.0, 70.0, -5.0], "yaw": 0.0, "pitch": 45.0}
    assert main(["view", "remove", "here"]) == 0
    assert main(["view", "list"]) == 0
    assert capsys.readouterr().out.splitlines()[-3:] == [
        "told Alex  (teleport target blocked; sent without the button; the nearest place to stand "
        "there has the eyes at 10 65.62 -5)",
        "removed 1 view",
        "hall  eye 10.0 70.0 -5.0  yaw 0.0  pitch 45.0  fov 80"]


@pytest.mark.parametrize("argv, message", [
    (["view", "put", "top", "--eye", "0", "0", "0", "--yaw", "0", "--pitch", "0"], "it is a built-in view"),
    (["view", "put", "x", "--from-player", "Steve"], "No player named Steve is in the world; players: none."),
    (["view", "remove", "hall"], "No view is named 'hall'; views: none"),
    (["tell", "hi", "--tp", "hall"], "No view is named 'hall'"),
])
def test_a_view_that_cannot_be_used_is_refused(plugin, capsys, argv, message):
    plugin.script("players", {"total": 0, "items": []})
    assert main(argv) == 1
    assert message in capsys.readouterr().err
