"""`.buildex/` in the current directory: config.toml (url, world, token) and the catalog."""
import json
import os
import tomllib
from pathlib import Path

from ._client import DEFAULT_URL
from .errors import BuildexError


def store():
    return Path.cwd() / ".buildex"


def path():
    return store() / "config.toml"


def read():
    """The saved connection settings; the URL defaults to loopback when nothing is saved."""
    file = path()
    config = {"url": DEFAULT_URL, "world": None, "token": None}
    if file.is_file():
        try:
            with open(file, "rb") as handle:
                saved = tomllib.load(handle)
        except tomllib.TOMLDecodeError as error:
            raise BuildexError(f"{file} is not valid TOML ({error}); "
                               f"rewrite it with `buildex connect`") from None
        for key in config:
            value = saved.get(key)
            if value is not None and not isinstance(value, str):
                raise BuildexError(f"{key} in {file} must be a string, got {value!r}")
            if value is not None:
                config[key] = value
    return config


def require_world(config):
    if not config["world"]:
        raise BuildexError("No world is configured in .buildex/config.toml. "
                           "Run `buildex connect --world NAME` first.")
    return config


def write(config):
    """Write url, world and token (when set). The file is readable by its owner only, since
    it may hold the token."""
    file = path()
    file.parent.mkdir(parents=True, exist_ok=True)
    # A JSON string literal is also a valid TOML basic string.
    lines = [f"{key} = {json.dumps(config[key], ensure_ascii=False)}\n" for key in ("url", "world", "token")
             if config.get(key)]
    # Written beside the target and moved into place, so a symlink at the target is replaced
    # rather than followed.
    partial = file.with_name(file.name + ".partial")
    partial.unlink(missing_ok=True)
    descriptor = os.open(partial, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
        os.fchmod(handle.fileno(), 0o600)
        handle.writelines(lines)
    os.replace(partial, file)
