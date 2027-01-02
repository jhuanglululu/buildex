"""Synchronous client for the Buildex plugin's WebSocket protocol."""
import json
import os
import re
import uuid
from pathlib import Path

from websockets.exceptions import ConnectionClosed, InvalidHandshake, InvalidURI
from websockets.sync.client import connect

from . import _section
from .errors import BuildexError, PluginError

PROTOCOL = 2
DEFAULT_URL = "ws://127.0.0.1:25570/buildex"
_HASH = re.compile(r"[0-9a-f]{1,128}")


class ConnectionLost(BuildexError):
    """The connection closed before the plugin replied."""


class Client:
    """One connection to the plugin. `hello` must be the first request."""

    MAX_SECTIONS_PER_REQUEST = 4096
    ITEMS_PER_PAGE = 500

    def __init__(self, url=DEFAULT_URL, token=None, open_timeout=10):
        self.url = url
        self._token = token
        self._open_timeout = open_timeout
        self._next_id = 1
        self._world = None
        self._socket = self._open()

    def _open(self):
        headers = {"Authorization": f"Bearer {self._token}"} if self._token else None
        try:
            socket = connect(self.url, additional_headers=headers, max_size=None,
                             open_timeout=self._open_timeout)
        except InvalidURI:
            raise BuildexError(f"Invalid plugin URL {self.url!r}; expected "
                               f"ws://HOST:PORT/buildex or wss://HOST:PORT/buildex") from None
        except (OSError, TimeoutError, InvalidHandshake) as error:
            raise BuildexError(f"Cannot connect to the plugin at {self.url}: {error}. Check that "
                               f"the server is running and that the URL (set with "
                               f"`buildex connect --url URL`) is right.") from None
        # The connection outlives this call; entering it tells websockets that is intended.
        return socket.__enter__()

    def close(self):
        self._socket.close()

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()

    # Requests ------------------------------------------------------------------------------

    def request(self, op, params=None):
        """Send one request and return its result; a plugin error raises PluginError."""
        id = self._next_id
        self._next_id += 1
        message = json.dumps({"id": id, "op": op, "params": params or {}}, separators=(",", ":"))
        try:
            self._socket.send(message)
            reply = self._socket.recv()
        except ConnectionClosed as error:
            raise ConnectionLost(f"The plugin at {self.url} closed the connection during "
                                 f"{op}: {error}") from None
        if not isinstance(reply, str):
            raise BuildexError(f"The plugin replied to {op} with a binary frame; "
                               f"expected a JSON text frame")
        reply = json.loads(reply)
        if reply.get("id") != id:
            raise BuildexError(f"The plugin replied with id {reply.get('id')!r} to request {id} ({op})")
        if not reply.get("ok"):
            error = reply.get("error") or {}
            raise PluginError(error.get("code", "unknown"), error.get("message", f"{op} failed"),
                              error)
        return reply.get("result", {})

    def _binary(self, op):
        try:
            frame = self._socket.recv()
        except ConnectionClosed as error:
            raise ConnectionLost(f"The plugin at {self.url} closed the connection during "
                                 f"{op}: {error}") from None
        if isinstance(frame, str):
            raise BuildexError(f"The plugin sent a text frame where {op} announced a section frame")
        return frame

    def hello(self, world=None):
        """Select the world for this connection; returns plugin and world facts. Without a world,
        which only the simc server takes, the connection can only list and create worlds."""
        params = {"protocol": PROTOCOL}
        if world is not None:
            params["world"] = world
        result = self.request("hello", params)
        self._world = world
        return result

    def catalog(self, store):
        """The block catalog, kept on disk as `<store>/catalog/<hash>.json` and fetched only
        when the plugin's hash differs from the stored one."""
        folder = Path(store) / "catalog"
        stored = sorted(folder.glob("*.json"), key=lambda path: path.stat().st_mtime) if folder.is_dir() else []
        have = stored[-1].stem if stored else None
        result = self.request("catalog", {"have": have} if have else {})
        if result.get("unchanged"):
            if result.get("hash") != have:
                raise BuildexError(f"The plugin reported catalog {result.get('hash')!r} unchanged, "
                                   f"but the stored catalog is {have!r}")
            with open(stored[-1], encoding="utf-8") as file:
                return json.load(file)
        hash = result.get("hash")
        if not isinstance(hash, str) or not _HASH.fullmatch(hash):
            raise BuildexError(f"The plugin sent catalog hash {hash!r}; expected lowercase hex digits")
        folder.mkdir(parents=True, exist_ok=True)
        partial = folder / f"{hash}.json.partial"
        with open(partial, "w", encoding="utf-8") as file:
            json.dump(result, file, separators=(",", ":"))
        os.replace(partial, folder / f"{hash}.json")
        for path in stored:
            if path.stem != hash:
                path.unlink(missing_ok=True)
        return result

    def get_sections(self, branch, at):
        """Sections at these section positions of a branch, as Section objects in `at` order.

        The binary frames follow the reply in the order of `at`, one per position."""
        at = [list(position) for position in at]
        if len(at) > self.MAX_SECTIONS_PER_REQUEST:
            raise BuildexError(f"get_sections takes at most {self.MAX_SECTIONS_PER_REQUEST} "
                               f"positions, got {len(at)}")
        result = self.request("get_sections", {"branch": branch, "at": at})
        sent = result.get("sent")
        frames = [self._binary("get_sections") for _ in range(sent if type(sent) is int else 0)]
        if sent != len(at):
            raise BuildexError(f"The plugin sent {sent!r} sections for {len(at)} requested positions")
        sections = []
        for position, frame in zip(at, frames):
            if len(frame) < 32:
                raise BuildexError(f"Section frame for {position} has only {len(frame)} bytes")
            hash, data = frame[:32].decode("ascii", "replace"), frame[32:]
            if _section.section_hash(data) != hash:
                raise BuildexError(f"Section {position} has hash {hash} in its frame, but its "
                                   f"bytes hash to {_section.section_hash(data)}")
            sections.append(_section.decode(data))
        return sections

    def capture(self, branch, box, have):
        """Capture a box: returns (result, frames). `frames` yields (hash, bytes) for each of
        the result's `sent` binary frames, each hash checked against its bytes; it must be
        exhausted before the next request."""
        result = self.request("capture", {"branch": branch, "box": list(box), "have": list(have)})
        sent = result.get("sent")
        if type(sent) is not int or sent < 0:
            raise BuildexError(f"The plugin's capture reply has sent={sent!r}; expected a count")

        def frames():
            for _ in range(sent):
                frame = self._binary("capture")
                if len(frame) < 32:
                    raise BuildexError(f"A capture frame has only {len(frame)} bytes")
                hash, data = frame[:32].decode("ascii", "replace"), bytes(frame[32:])
                if _section.section_hash(data) != hash:
                    raise BuildexError(f"A capture frame names hash {hash}, but its bytes hash "
                                       f"to {_section.section_hash(data)}; nothing was saved")
                yield hash, data
        return result, frames()

    def publish(self, branch):
        """The branch as a map: returns ({world, branch, regions, chunks}, the bytes of its
        world.simc), checked against their hash."""
        result = self.request("publish", {"branch": branch})
        if result.get("sent") != 1:
            raise BuildexError(f"The plugin's publish reply has sent={result.get('sent')!r}; "
                               f"expected 1")
        frame = self._binary("publish")
        hash, data = frame[:32].decode("ascii", "replace"), bytes(frame[32:])
        if _section.section_hash(data) != hash:
            raise BuildexError(f"The map's frame names hash {hash}, but its bytes hash to "
                               f"{_section.section_hash(data)}; nothing was written")
        return result, data

    def commit(self, branch, kind, label, origin, states, cells, reads, data=None, request_id=None):
        """Commit staged cells as one checkpoint and return it, or None when no cell changed
        (the plugin then makes no checkpoint).

        If the connection drops before the reply, the same request_id is sent once more on a
        new connection; the plugin returns the existing checkpoint if the first one landed."""
        params = {"branch": branch, "request_id": request_id or str(uuid.uuid4()), "kind": kind,
                  "label": label, "origin": list(origin), "states": states, "cells": cells,
                  "reads": reads}
        if data:
            params["data"] = data
        return self._resendable("commit", params)["checkpoint"]

    def _resendable(self, op, params):
        """Send a request carrying a request_id. If the connection drops before the reply, send
        it once more on a new connection; the plugin answers a repeated request_id with the
        checkpoint it already made."""
        try:
            return self.request(op, params)
        except ConnectionLost:
            if self._world is None:
                raise
            self._socket = self._open()
            self.hello(self._world)
            return self.request(op, params)

    def log(self, branch, page=1, limit=50):
        """A page of the branch's checkpoints, newest first: {items, total}."""
        return self.request("log", {"branch": branch, "page": page, "limit": limit})

    def diff(self, branch, checkpoint=None, page=1, limit=50):
        """A page of one checkpoint's changes, the newest checkpoint when none is named:
        {checkpoint, items: [{at, before, after}], total}."""
        params = {"branch": branch, "page": page, "limit": limit}
        if checkpoint is not None:
            params["checkpoint"] = checkpoint
        return self.request("diff", params)

    def undo(self, branch, count=1, keep=False):
        """Undo the branch's newest `count` checkpoints: {undone, restored, overridden: {items,
        total}, skipped: {items, total}, box}. With keep, changed cells are left alone."""
        return self.request("undo", self._rewind_params(branch, count, keep))

    def redo(self, branch, count=1, keep=False):
        """Redo the branch's `count` most recently undone checkpoints: {redone, restored,
        overridden, skipped, box}. With keep, changed cells are left alone."""
        return self.request("redo", self._rewind_params(branch, count, keep))

    @staticmethod
    def _rewind_params(branch, count, keep):
        params = {"branch": branch, "count": count}
        if keep:
            params["keep"] = True
        return params

    # Worlds --------------------------------------------------------------------------------

    def world_list(self):
        """The server's worlds: [{name, kind}], where kind is "flat" or "void"."""
        return self.request("world_list")["items"]

    def world_create(self, name, kind):
        return self.request("world_create", {"name": name, "kind": kind})["world"]

    # Worktrees -----------------------------------------------------------------------------

    def worktree_create(self, name):
        return self.request("worktree_create", {"name": name})["worktree"]

    def worktree_list(self):
        return self.request("worktree_list")["items"]

    def worktree_diff(self, name, page=1, limit=50, summary=False):
        return self.request("worktree_diff", {"name": name, "page": page, "limit": limit,
                                              "summary": summary})

    def worktree_changes(self, name):
        cursor = None
        while True:
            result = self.request("worktree_diff", {"name": name, "cursor": cursor,
                                                    "limit": self.ITEMS_PER_PAGE})
            yield from result["items"]
            cursor = result.get("next")
            if cursor is None:
                return

    def feedback_list(self):
        return self._every_item("feedback_list", {})

    def feedback_resolve(self, id):
        return self.request("feedback_resolve", {"id": id})["resolved"]

    def worktree_remove(self, name, force=False):
        params = {"name": name}
        if force:
            params["force"] = True
        return self.request("worktree_remove", params)

    def worktree_conflicts(self, a, b, page=1, limit=50):
        """{items: [{at, a, b, base?}], total, box}."""
        return self.request("worktree_conflicts", {"a": a, "b": b, "page": page, "limit": limit})

    def worktree_yield(self, name, to, box=None):
        """NAME gives way to `to` where they conflict, only inside box when given:
        {dropped, checkpoint?}."""
        params = {"name": name, "to": to}
        if box is not None:
            params["box"] = list(box)
        return self.request("worktree_yield", params)

    def worktree_sync(self, name):
        return self.request("worktree_sync", {"name": name})

    def worktree_merge(self, name, request_id=None):
        """The merge checkpoint on main; resent once on a lost reply, like commit."""
        params = {"name": name, "request_id": request_id or str(uuid.uuid4())}
        return self._resendable("worktree_merge", params)["checkpoint"]

    # Communication -------------------------------------------------------------------------

    def players(self):
        """Players in the world: [{name, eye, yaw, pitch, feet, target?}]."""
        return self.request("players")["items"]

    def region_put(self, name, box, tags=None, color=None, description=None, ttl_seconds=None):
        """The stored region {name, box, tags, color, description, expires?}. For a region that
        exists, the tags, color and description not given are kept."""
        params = {"name": name, "box": list(box)}
        for key, value in (("tags", tags), ("color", color), ("description", description),
                           ("ttl_seconds", ttl_seconds)):
            if value is not None:
                params[key] = value
        return self.request("region_put", params)["region"]

    def region_tag(self, name, add=None, remove=None):
        """Add and remove manual tags; returns the region."""
        params = {"name": name}
        if add:
            params["add"] = list(add)
        if remove:
            params["remove"] = list(remove)
        return self.request("region_tag", params)["region"]

    def region_list(self, tags=None):
        """Every region, or those with any of the tags, by name: [{name, box, tags, color,
        description, expires?, script?, branch?}]."""
        return self._every_item("region_list", {"tags": list(tags)} if tags else {})

    def _every_item(self, op, params):
        """The items of every page of a list."""
        items = []
        while True:
            page = {"page": len(items) // self.ITEMS_PER_PAGE + 1, "limit": self.ITEMS_PER_PAGE}
            result = self.request(op, {**page, **params})
            items += result["items"]
            if len(result["items"]) < self.ITEMS_PER_PAGE:
                return items

    def region_remove(self, names=None, tags=None, all=False):
        """Remove regions by exactly one of names, tags or all; returns the removed names."""
        return self.request("region_remove", self._targets(names, tags, all))["removed"]

    def region_show(self, names=None, tags=None, all=False):
        """Show regions to every player online in the world; returns those players' names."""
        return self.request("region_show", self._targets(names, tags, all))["players"]

    def region_hide(self, names=None, tags=None, all=False):
        """Hide regions from every player online in the world; returns those players' names."""
        return self.request("region_hide", self._targets(names, tags, all))["players"]

    @staticmethod
    def _targets(names, tags, all):
        if all:
            return {"all": True}
        return {"tags": list(tags)} if tags else {"names": list(names)}

    def region_save_script(self, script, branch, regions):
        """Replace the regions this script saved on the branch by these: {saved, removed}, both
        full names (`gate+other` for a `gate` saved on the worktree `other`)."""
        return self.request("region_save_script",
                            {"script": script, "branch": branch, "regions": regions})

    def annotation_put(self, id, kind, shape, text=None, color=None, ttl_seconds=None):
        """`shape` is {"from": a, "to": b} for a line or {"at": position} for a label."""
        params = {"id": id, "kind": kind, **shape}
        for key, value in (("text", text), ("color", color), ("ttl_seconds", ttl_seconds)):
            if value is not None:
                params[key] = value
        return self.request("annotation_put", params)["annotation"]

    def annotation_list(self):
        return self._every_item("annotation_list", {})

    def annotation_remove(self, id):
        return self.request("annotation_remove", {"id": id})

    def tell(self, text, player=None, teleport=None):
        """{delivered: [names], blocked?}; teleport is {eye, yaw?, pitch?}."""
        params = {"text": text}
        if player is not None:
            params["player"] = player
        if teleport is not None:
            params["teleport"] = teleport
        return self.request("tell", params)
