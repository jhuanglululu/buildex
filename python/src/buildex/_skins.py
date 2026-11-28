"""Player skins for `buildex picture`: the renderer lists the skin URLs its captures need, and
the skins not stored yet are downloaded into .buildex/skins/<hex>.png.

The URLs come from server data, so only textures.minecraft.net/texture/<hex> is fetched, and
only <hex>.png is written."""
import os
import re
import subprocess
import sys
import urllib.error
import urllib.request
from urllib.parse import urlsplit

from . import _config
from .errors import BuildexError

HOST = "textures.minecraft.net"
PATH = re.compile(r"/texture/([0-9a-fA-F]{1,128})")
MAX_BYTES = 1 << 20
TIMEOUT = 10
PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
OLD_RENDERER = ("The renderer does not know the `skins` command; players get the default skin. "
                "Rebuild it with `swift build -c release` in renderer/.")


def folder():
    return _config.store() / "skins"


def prepare(renderer, sections, manifests):
    """Download the skins the captures need; returns the skins folder to pass with --skins, or
    None when the renderer cannot take one. Problems are warnings: the picture is rendered
    anyway, with the default skin where one is missing."""
    listed = subprocess.run([renderer, "skins", "--sections", str(sections), *map(str, manifests)],
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if listed.returncode != 0:
        # An older renderer reads `skins` as a manifest and fails on the missing --assets.
        if "--assets is required" in listed.stderr or "skins" not in listed.stderr:
            _warn(OLD_RENDERER)
        else:
            _warn(f"The renderer could not list skins ({listed.stderr.strip()}); "
                  f"players get the default skin.")
        return None
    sys.stderr.write(listed.stderr)
    target = folder()
    target.mkdir(parents=True, exist_ok=True)
    wanted = []
    for line in listed.stdout.splitlines():
        url = line.strip()
        if not url:
            continue
        hex = skin_hex(url)
        if hex is None:
            _warn(f"Skipping skin URL {url!r}: only https://{HOST}/texture/<hex> is fetched.")
        elif hex not in wanted:
            wanted.append(hex)
    for hex in wanted:
        path = target / f"{hex}.png"
        if path.is_file():
            continue
        try:
            download(hex, path)
        except Exception as error:      # any failure leaves this player with the default skin
            _warn(f"Skin {hex} not downloaded ({error}); that player gets the default skin.")
    return target


def skin_hex(url):
    """The texture hash of an http(s)://textures.minecraft.net/texture/<hex> URL, else None."""
    try:
        parts = urlsplit(url)
    except ValueError:
        return None
    if parts.scheme not in ("http", "https") or parts.netloc != HOST:
        return None
    if parts.query or parts.fragment:
        return None
    match = PATH.fullmatch(parts.path)
    return match.group(1) if match else None


def download(hex, path):
    """Fetch the skin over https into path, through a temporary name in the same folder."""
    url = f"https://{HOST}/texture/{hex}"
    with _open(url) as response:
        final = urlsplit(response.geturl())
        if final.scheme != "https" or final.netloc != HOST:
            raise BuildexError(f"redirected to {response.geturl()}")
        data = response.read(MAX_BYTES + 1)
    if len(data) > MAX_BYTES:
        raise BuildexError(f"larger than {MAX_BYTES} bytes")
    if not data.startswith(PNG_SIGNATURE):
        raise BuildexError("not a PNG file")
    partial = path.with_name(f".{path.name}.{os.getpid()}.part")
    try:
        partial.write_bytes(data)
        os.replace(partial, path)
    finally:
        partial.unlink(missing_ok=True)


class _SameHost(urllib.request.HTTPRedirectHandler):
    """Follows a redirect only to https on the skin host."""

    def redirect_request(self, request, fp, code, message, headers, newurl):
        target = urlsplit(newurl)
        if target.scheme != "https" or target.netloc != HOST:
            raise urllib.error.HTTPError(newurl, code, f"redirect to {newurl} refused", headers, fp)
        return super().redirect_request(request, fp, code, message, headers, newurl)


def _open(url):
    opener = urllib.request.build_opener(_SameHost())
    request = urllib.request.Request(url, headers={"User-Agent": "buildex"})
    return opener.open(request, timeout=TIMEOUT)


def _warn(message):
    print(f"warning: {message}", file=sys.stderr)
