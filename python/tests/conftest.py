import textwrap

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
