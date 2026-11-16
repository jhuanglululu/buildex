"""An in-process stand-in for the Buildex plugin: hello, catalog, get_sections and commit over
an in-memory world, speaking the real wire format."""
import hashlib
import json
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
]


def encode_section(states_by_cell):
    """Section bytes for 4,096 state strings in cell order, with one biome and no block entities."""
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
    out += struct.pack("<I", 2) + b"{}"
    return bytes(out)


class FakePlugin:
    """world maps (x, y, z) to a state string; unset cells are air. `requests` records every
    (op, params) received, in order; `commits` the accepted commit params."""

    def __init__(self, world_name="world", min_y=-64, max_y=319):
        self.world_name = world_name
        self.min_y, self.max_y = min_y, max_y
        self.world = {}
        self.requests = []
        self.commits = []
        self._checkpoints = 0
        self._server = serve(self._handle, "127.0.0.1", 0, max_size=None)
        self.url = f"ws://127.0.0.1:{self._server.socket.getsockname()[1]}/buildex"
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)
        self._thread.start()

    def close(self):
        self._server.shutdown()
        self._thread.join()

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
        if params.get("protocol") != 1:
            raise _Refused("protocol_mismatch", f"Protocol {params.get('protocol')} is not 1.")
        if params.get("world") != self.world_name:
            raise _Refused("world_not_found",
                           f"No world is named {params.get('world')!r}; worlds: {self.world_name}.")
        return {"plugin_version": "0.0.0-test", "minecraft_version": "26.3",
                "world": {"name": self.world_name, "min_y": self.min_y, "max_y": self.max_y},
                "worlds": [self.world_name], "limits": {}}, []

    def _catalog(self, params):
        if params.get("have") == CATALOG_HASH:
            return {"hash": CATALOG_HASH, "unchanged": True}, []
        return {"hash": CATALOG_HASH, "blocks": CATALOG}, []

    def _check_branch(self, branch):
        if branch != "main":
            raise _Refused("worktree_not_found",
                           f"No worktree is named {branch!r}; worktrees arrive in a later version.")

    def _get_sections(self, params):
        self._check_branch(params["branch"])
        frames = []
        for sx, sy, sz in params["at"]:
            cells = [self.world.get((sx * 16 + x, sy * 16 + y, sz * 16 + z), AIR)
                     for y in range(16) for z in range(16) for x in range(16)]
            data = encode_section(cells)
            frames.append(hashlib.sha256(data).digest()[:16].hex().encode() + data)
        return {"sent": len(frames)}, frames

    def _commit(self, params):
        self._check_branch(params["branch"])
        states = params["states"]
        for x, y, z, index in params["reads"]:
            if self.world.get((x, y, z), AIR) != states[index]:
                raise _Refused("world_changed", f"The block at [{x}, {y}, {z}] changed since "
                                                f"the script read it; run the script again.")
        # Like the plugin, count only cells whose state changes (the fake keeps no data).
        changed = [(x, y, z, states[index]) for x, y, z, index in params["cells"]
                   if self.world.get((x, y, z), AIR) != states[index]]
        replaced = sum(self.world.get((x, y, z), AIR) != AIR for x, y, z, _ in changed)
        palette = {}
        for x, y, z, state in changed:
            self.world[(x, y, z)] = state
            id = state.split("[", 1)[0]
            palette[id] = palette.get(id, 0) + 1
        xs, ys, zs = zip(*((x, y, z) for x, y, z, _ in changed)) if changed else ((), (), ())
        self._checkpoints += 1
        self.commits.append(params)
        return {"checkpoint": {
            "id": f"cp-{self._checkpoints}", "branch": params["branch"], "kind": params["kind"],
            "label": params["label"], "origin": params["origin"], "time": "2026-11-16T00:00:00Z",
            "placed": len(changed), "replaced": replaced,
            "box": [min(xs), min(ys), min(zs), max(xs), max(ys), max(zs)] if changed else None,
            "palette": palette,
            "request_id": params["request_id"]}}, []


class _Refused(Exception):
    def __init__(self, code, message):
        self.code, self.message = code, message
