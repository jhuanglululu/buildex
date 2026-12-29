"""An in-process stand-in for the Buildex plugin: hello, catalog, get_sections and commit over
an in-memory world, speaking the real wire format."""
import hashlib
import json
import re
import struct
import threading

from websockets.sync.server import serve

AIR = "minecraft:air"
CATALOG_HASH = "0123456789abcdef0123456789abcdef"

_SIDES = ("north", "east", "south", "west")


def _entry(id, properties=None, tags=(), sturdy="none"):
    properties = properties or {}
    default = id
    if properties:
        default += "[" + ",".join(f"{k}={v[0]}" for k, v in sorted(properties.items())) + "]"
    return {"id": id, "default_state": default, "properties": properties, "tags": list(tags),
            "sturdy": sturdy, "cover": "none" if sturdy == "none" else "all"}


CATALOG = [
    _entry("minecraft:air"),
    _entry("minecraft:stone", sturdy="all"),
    _entry("minecraft:stone_bricks", sturdy="all"),
    _entry("minecraft:glass", sturdy="all"),
    _entry("minecraft:oak_planks", sturdy="all"),
    _entry("minecraft:oak_fence",
           {side: ["false", "true"] for side in (*_SIDES, "waterlogged")},
           tags=("minecraft:fences", "minecraft:wooden_fences")),
    _entry("minecraft:sand", sturdy="all", tags=("minecraft:sand",)),
    _entry("minecraft:grass_block", sturdy="all", tags=("minecraft:supports_vegetation",)),
    _entry("minecraft:short_grass", tags=("minecraft:replaceable", "minecraft:washed_away_by_fluids")),
    _entry("minecraft:torch", tags=("minecraft:washed_away_by_fluids",)),
    _entry("minecraft:water", {"level": [str(n) for n in range(16)]}, tags=("minecraft:replaceable",)),
    _entry("minecraft:oak_door", {"facing": ["north", "south", "west", "east"],
                                  "half": ["lower", "upper"], "open": ["false", "true"]},
           tags=("minecraft:doors",)),
    _entry("minecraft:red_banner", {"rotation": [str(n) for n in range(16)]}),
    _entry("minecraft:oak_sign", {"rotation": [str(n) for n in range(16)], "waterlogged": ["false", "true"]}),
    _entry("minecraft:oak_wall_sign", {"facing": ["north", "south", "west", "east"],
                                       "waterlogged": ["false", "true"]},
           tags=("minecraft:wall_signs",)),
    _entry("minecraft:oak_hanging_sign", {"attached": ["false", "true"],
                                          "rotation": [str(n) for n in range(16)],
                                          "waterlogged": ["false", "true"]}),
    _entry("minecraft:oak_wall_hanging_sign", {"facing": ["north", "south", "west", "east"],
                                               "waterlogged": ["false", "true"]}),
]


def encode_section(states_by_cell, block_entities=None):
    """Section bytes for 4,096 state strings in cell order, with one biome, and block-entity data
    keyed by cell index."""
    palette = list(dict.fromkeys(states_by_cell))
    out = bytearray(b"BXS1")
    out += struct.pack("<H", len(palette))
    for state in palette:
        raw = state.encode()
        out += struct.pack("<H", len(raw)) + raw
    if len(palette) > 1:
        index = {state: i for i, state in enumerate(palette)}
        out += struct.pack("<4096H", *(index[state] for state in states_by_cell))
    biome = b"minecraft:plains"
    out += struct.pack("<H", 1) + struct.pack("<H", len(biome)) + biome
    data = json.dumps({str(index): value for index, value in (block_entities or {}).items()}).encode()
    out += struct.pack("<I", len(data)) + data
    return bytes(out)


class FakePlugin:
    """world maps (x, y, z) to a state string; unset cells are air. `requests` records every
    (op, params) received, in order; `commits` the accepted commit params. Checkpoint n is
    stamped 2026-11-16 06:3n UTC."""

    def __init__(self, world_name="world", min_y=-64, max_y=319):
        self.world_name = world_name
        self.min_y, self.max_y = min_y, max_y
        self.world = {}
        # (x, y, z) -> block-entity data as sections carry it.
        self.block_entities = {}
        # State -> collision boxes, where they are not a full block (air: none).
        self.collision = {}
        self.requests = []
        self.commits = []
        self._checkpoints = 0
        # Main's log, oldest first: (checkpoint, [(position, before, after), ...]).
        self.history = []
        # Undone checkpoints, most recently undone last: (checkpoint, changes, {position: the
        # block undo found there}) for the cells undo wrote.
        self.undone = []
        # How many overridden or skipped cells undo and redo list; the rest only count.
        self.listed_items = 100
        # op -> ("result", value) or ("error", error object): canned replies for operations
        # whose semantics the fake does not model (worktrees, players, annotations, tell, tagging,
        # showing and hiding regions).
        self._scripted = {}
        # Entity records captures include; when true, the next capture's first frame is sent
        # with one byte changed after hashing.
        self.entities = []
        self.corrupt_next_capture = False
        self._captures = 0
        # Whether this is the simc server, whose hello takes no world, and not the Paper plugin.
        self.simc = False
        # Names of worktrees. Their blocks are not modeled: they are those of main.
        self.worktrees = set()
        # What `publish` sends as world.simc; None is a server without it, as the Paper plugin.
        self.map = None
        # Regions: full name (`gate+other` on the worktree `other`) -> region record as the
        # protocol gives it.
        self.regions = {}
        self._server = serve(self._handle, "127.0.0.1", 0, max_size=None)
        self.url = f"ws://127.0.0.1:{self._server.socket.getsockname()[1]}/buildex"
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)
        self._thread.start()

    def close(self):
        self._server.shutdown()
        self._thread.join()

    def script(self, op, result=None, error=None):
        """Answer every later `op` request with this result, or with this error object."""
        self._scripted[op] = ("error", error) if error is not None else ("result", result)

    def ops(self, op):
        return [params for name, params in self.requests if name == op]

    def _handle(self, connection):
        if connection.request.path != "/buildex":
            connection.close(1008, "unknown path")
            return
        for message in connection:
            request = json.loads(message)
            op, params = request["op"], request["params"]
            self.requests.append((op, params))
            frames = []
            if op in self._scripted:
                kind, value = self._scripted[op]
                reply = ({"id": request["id"], "ok": False, "error": value} if kind == "error"
                         else {"id": request["id"], "ok": True, "result": value})
                connection.send(json.dumps(reply))
                continue
            try:
                result, frames = getattr(self, "_" + op)(params)
                reply = {"id": request["id"], "ok": True, "result": result}
            except _Refused as refused:
                reply = {"id": request["id"], "ok": False,
                         "error": {"code": refused.code, "message": refused.message}}
            connection.send(json.dumps(reply))
            for frame in frames:
                connection.send(frame)

    # Operations ------------------------------------------------------------------------------

    def _hello(self, params):
        if params.get("protocol") != 2:
            raise _Refused("protocol_mismatch", f"Protocol {params.get('protocol')} is not 2.")
        if params.get("world") is None:
            if not self.simc:
                raise _Refused("invalid_params", "Missing params.world.")
            return {"plugin_version": "0.0.0-simc", "minecraft_version": "26.4.1",
                    "worlds": [self.world_name], "limits": {}}, []
        if params.get("world") != self.world_name:
            raise _Refused("world_not_found",
                           f"No world is named {params.get('world')!r}; worlds: {self.world_name}.")
        return {"plugin_version": "0.0.0-test", "minecraft_version": "26.4.1",
                "world": {"name": self.world_name, "min_y": self.min_y, "max_y": self.max_y},
                "worlds": [self.world_name], "limits": {}}, []

    def _catalog(self, params):
        if params.get("have") == CATALOG_HASH:
            return {"hash": CATALOG_HASH, "unchanged": True}, []
        return {"hash": CATALOG_HASH, "blocks": CATALOG}, []

    def _check_branch(self, branch):
        if branch != "main" and branch not in self.worktrees:
            raise _Refused("worktree_not_found", f"No worktree is named {branch!r}.")

    def _worktree_list(self, params):
        return {"items": [{"name": name, "checkpoints": 0, "cells": 0, "box": None,
                           "merged_at": None} for name in sorted(self.worktrees)]}, []

    def _worktree_remove(self, params):
        self._check_branch(params["name"])
        self.worktrees.remove(params["name"])
        for name in [name for name in self.regions if name.endswith("+" + params["name"])]:
            del self.regions[name]
        return {}, []

    def _section(self, sx, sy, sz):
        """(hash, bytes, states) of one section of the world."""
        cells = [self.world.get((sx * 16 + x, sy * 16 + y, sz * 16 + z), AIR)
                 for y in range(16) for z in range(16) for x in range(16)]
        entities = {((y & 15) * 16 + (z & 15)) * 16 + (x & 15): value
                    for (x, y, z), value in self.block_entities.items()
                    if (x >> 4, y >> 4, z >> 4) == (sx, sy, sz)}
        data = encode_section(cells, entities)
        return hashlib.sha256(data).digest()[:16].hex(), data, set(cells)

    def _get_sections(self, params):
        self._check_branch(params["branch"])
        frames = []
        for at in params["at"]:
            hash, data, _ = self._section(*at)
            frames.append(hash.encode() + data)
        return {"sent": len(frames)}, frames

    def _capture(self, params):
        self._check_branch(params["branch"])
        x1, y1, z1, x2, y2, z2 = params["box"]
        have = set(params["have"])
        sections, frames, states = [], [], set()
        for sy in range(max(y1, self.min_y) >> 4, (min(y2, self.max_y) >> 4) + 1):
            for sz in range(z1 >> 4, (z2 >> 4) + 1):
                for sx in range(x1 >> 4, (x2 >> 4) + 1):
                    hash, data, cells = self._section(sx, sy, sz)
                    sections.append({"at": [sx, sy, sz], "hash": hash})
                    states |= cells
                    if hash not in have:
                        frames.append(hash.encode() + data)
        self._captures += 1
        result = {
            "world": self.world_name, "branch": params["branch"], "box": params["box"],
            "captured_at": f"2026-11-16T07:{self._captures:02d}:00Z", "minecraft_version": "26.4.1",
            "sections": sections,
            "states": {state: {"shade_brightness": 1.0, "collision_full": state != AIR,
                               "solid_render": state != AIR, "light_dampening": 0 if state == AIR else 15,
                               "light_emission": 0, "emissive_rendering": False,
                               "dynamic_shape": False,
                               "collision": self.collision.get(
                                   state, [] if state == AIR else [[0, 0, 0, 1, 1, 1]])}
                       for state in sorted(states)}}
        if self.entities:
            data = json.dumps(self.entities).encode()
            hash = hashlib.sha256(data).digest()[:16].hex()
            result["entities"] = hash
            if hash not in have:
                frames.append(hash.encode() + data)
        if self.corrupt_next_capture and frames:
            self.corrupt_next_capture = False
            frames[0] = frames[0][:-1] + bytes([frames[0][-1] ^ 1])
        result["sent"] = len(frames)
        return result, frames

    def _publish(self, params):
        if self.map is None:
            raise _Refused("unknown_op", 'Unknown op "publish"; update the older side.')
        self._check_branch(params["branch"])
        shown = {name: region for name, region in self.regions.items() if "+" not in name}
        for name, region in self.regions.items():
            if name.endswith("+" + params["branch"]):
                shown[name.split("+")[0]] = region
        regions = [{"name": name, **{key: region[key] for key in ("box", "tags", "color",
                                                                  "description")}}
                   for name, region in sorted(shown.items())]
        hash = hashlib.sha256(self.map).digest()[:16].hex()
        return ({"world": self.world_name, "branch": params["branch"], "regions": regions,
                 "chunks": 2, "sent": 1}, [hash.encode() + self.map])

    def _commit(self, params):
        self._check_branch(params["branch"])
        states = params["states"]
        for x, y, z, index in params["reads"]:
            if self.world.get((x, y, z), AIR) != states[index]:
                raise _Refused("world_changed", f"The block at [{x}, {y}, {z}] changed since "
                                                f"the script read it; run the script again.")
        # Like the plugin, count only cells whose state or written data changes. Written data is
        # kept and shown in sections after the shown fields, as the plugin shows it.
        data = params.get("data") or {}
        shown = {"clientSnbt": "{}", "powered": False}

        def written(at):
            value = self.block_entities.get(at)
            return None if value is None else {k: v for k, v in value.items() if k not in shown}
        changed = [(x, y, z, states[index], data.get(str(i)))
                   for i, (x, y, z, index) in enumerate(params["cells"])
                   if (self.world.get((x, y, z), AIR), written((x, y, z)))
                   != (states[index], data.get(str(i)))]
        before = {(x, y, z): self.world.get((x, y, z), AIR) for x, y, z, _, _ in changed}
        replaced = sum(state != AIR for state in before.values())
        palette = {}
        for x, y, z, state, value in changed:
            self.world[(x, y, z)] = state
            if value is None:
                self.block_entities.pop((x, y, z), None)
            else:
                self.block_entities[(x, y, z)] = {**shown, **value}
            id = state.split("[", 1)[0]
            palette[id] = palette.get(id, 0) + 1
        self.commits.append(params)
        if not changed:
            # No checkpoint; undone checkpoints stay redoable.
            return {"checkpoint": None}, []
        xs, ys, zs = zip(*((x, y, z) for x, y, z, _, _ in changed))
        self._checkpoints += 1
        self.undone.clear()
        checkpoint = {
            "id": f"cp-{self._checkpoints}", "branch": params["branch"], "kind": params["kind"],
            "label": params["label"], "origin": params["origin"],
            "time": f"2026-11-16T06:{30 + self._checkpoints:02d}:00Z",
            "placed": len(changed), "replaced": replaced,
            "box": [min(xs), min(ys), min(zs), max(xs), max(ys), max(zs)],
            "palette": palette,
            "request_id": params["request_id"]}
        self.history.append((checkpoint, [((x, y, z), before[(x, y, z)], state)
                                          for x, y, z, state, _ in changed]))
        return {"checkpoint": checkpoint}, []

    @staticmethod
    def _page(items, params):
        start = (params["page"] - 1) * params["limit"]
        return items[start:start + params["limit"]]

    def _log(self, params):
        self._check_branch(params["branch"])
        newest = [checkpoint for checkpoint, _ in reversed(self.history)]
        return {"items": self._page(newest, params), "total": len(newest),
                "redoable": len(self.undone)}, []

    def _diff(self, params):
        self._check_branch(params["branch"])
        wanted = params.get("checkpoint")
        for checkpoint, changes in reversed(self.history):
            if wanted is None or checkpoint["id"] == wanted:
                items = [{"at": list(at), "before": before, "after": after}
                         for at, before, after in changes]
                return {"checkpoint": checkpoint, "items": self._page(items, params),
                        "total": len(items)}, []
        raise _Refused("checkpoint_not_found", f"main has no checkpoint {wanted}.")

    def _rewind_result(self, done, ids, restored, overridden, skipped):
        listed = self.listed_items
        return {done: ids, "restored": restored,
                "overridden": {"items": overridden[:listed], "total": len(overridden)},
                "skipped": {"items": skipped[:listed], "total": len(skipped)}, "box": None}, []

    def _undo(self, params):
        self._check_branch(params["branch"])
        keep = params.get("keep", False)
        undone, restored, overridden, skipped = [], 0, [], []
        for _ in range(min(params["count"], len(self.history))):
            checkpoint, changes = self.history.pop()
            undone.append(checkpoint["id"])
            found_by_cell = {}
            for at, before, after in changes:
                found = self.world.get(at, AIR)
                if found != after and keep:
                    skipped.append({"at": list(at), "expected": after, "found": found})
                    continue
                if found != after:
                    overridden.append({"at": list(at), "found": found})
                self.world[at] = before
                found_by_cell[at] = found
                restored += 1
            self.undone.append((checkpoint, changes, found_by_cell))
        return self._rewind_result("undone", undone, restored, overridden, skipped)

    def _redo(self, params):
        self._check_branch(params["branch"])
        if not self.undone:
            raise _Refused("nothing_to_redo", "main has no undone checkpoints to redo.")
        keep = params.get("keep", False)
        redone, restored, overridden, skipped = [], 0, [], []
        for _ in range(min(params["count"], len(self.undone))):
            checkpoint, changes, found_by_cell = self.undone.pop()
            redone.append(checkpoint["id"])
            changes = list(changes)
            for i, (at, before, after) in enumerate(changes):
                if at not in found_by_cell:
                    continue
                current = self.world.get(at, AIR)
                if current != before and keep:
                    skipped.append({"at": list(at), "expected": before, "found": current})
                    continue
                if current != before:
                    overridden.append({"at": list(at), "found": current})
                    # A later undo puts back the block redo overrode.
                    changes[i] = (at, current, after)
                self.world[at] = found_by_cell[at]
                restored += 1
            self.history.append((checkpoint, changes))
        return self._rewind_result("redone", redone, restored, overridden, skipped)

    @staticmethod
    def _check_region_name(name):
        if not re.fullmatch(r"[a-z0-9][a-z0-9_.:-]{0,63}", name):
            raise _Refused("invalid_params", f"Invalid region name {name!r}.")

    def _region_put(self, params):
        self._check_region_name(params["name"])
        region = {"name": params["name"], "box": params["box"],
                  "tags": [*params.get("tags", []), "from_agent"],
                  "color": params.get("color", "yellow"),
                  "description": params.get("description", "")}
        if "ttl_seconds" in params:
            region["expires"] = "2026-12-26T06:31:00Z"
        self.regions[params["name"]] = region
        return {"region": region}, []

    def _tagged(self, tags):
        return [name for name in sorted(self.regions)
                if set(tags) & set(self.regions[name].get("tags", []))]

    def _region_list(self, params):
        names = self._tagged(params["tags"]) if "tags" in params else sorted(self.regions)
        return {"items": self._page([self.regions[name] for name in names], params),
                "total": len(names)}, []

    def _region_remove(self, params):
        names = (sorted(self.regions) if params.get("all")
                 else self._tagged(params["tags"]) if "tags" in params else params["names"])
        for name in names:
            if name not in self.regions:
                raise _Refused("region_not_found", f"no region named {name}")
        for name in names:
            del self.regions[name]
        return {"removed": names}, []

    def _region_save_script(self, params):
        script, branch = params["script"], params["branch"]
        self._check_branch(branch)
        suffix = "" if branch == "main" else "+" + branch
        for region in params["regions"]:
            self._check_region_name(region["name"])
            for name in (region["name"], region["name"] + suffix):
                if name in self.regions and self.regions[name].get("script") != script:
                    raise _Refused("region_name_taken", f"Region {name!r} is somebody else's.")
        earlier = {name for name, region in self.regions.items()
                   if (region.get("script"), region.get("branch")) == (script, branch)}
        for name in earlier:
            del self.regions[name]
        for region in params["regions"]:
            name = region["name"] + suffix
            self.regions[name] = {
                "color": "lime", "description": "", **region, "name": name, "script": script,
                "branch": branch,
                "tags": [*region.get("tags", []), "from_script", "script_" + script.split(".")[0]]}
        saved = [region["name"] + suffix for region in params["regions"]]
        return {"saved": saved, "removed": sorted(earlier - set(saved))}, []


class _Refused(Exception):
    def __init__(self, code, message):
        self.code, self.message = code, message
