import os
import textwrap
import time

import pytest

from buildex.cli import main
from fake_plugin import FakePlugin


@pytest.fixture
def plugin(tmp_path, monkeypatch):
    """A fake plugin on a free port, connected with `buildex connect` from a fresh directory."""
    monkeypatch.chdir(tmp_path)
    fake = FakePlugin()
    try:
        assert main(["connect", "--url", fake.url, "--world", "world"]) == 0
        fake.requests.clear()
        yield fake
    finally:
        fake.close()


@pytest.fixture
def run(tmp_path):
    """run(source, *cli_args, name="build.py") writes the script and runs `buildex run` on it."""
    def run(source, *args, name="build.py"):
        script = tmp_path / name
        script.write_text(textwrap.dedent(source))
        return main(["run", str(script), *args])
    return run


@pytest.fixture
def tokyo():
    """Local time is Asia/Tokyo (UTC+9, no daylight saving)."""
    saved = os.environ.get("TZ")
    os.environ["TZ"] = "Asia/Tokyo"
    time.tzset()
    yield
    if saved is None:
        del os.environ["TZ"]
    else:
        os.environ["TZ"] = saved
    time.tzset()


@pytest.fixture
def home(tmp_path, monkeypatch):
    """An empty home folder, so assets and client jars are looked for there, and no renderer:
    BUILDEX_RENDER names a file that does not exist, so the checkout's renderer is not run."""
    folder = tmp_path / "home"
    folder.mkdir()
    monkeypatch.setenv("HOME", str(folder))
    monkeypatch.setenv("BUILDEX_RENDER", str(folder / "no-renderer"))
    return folder
