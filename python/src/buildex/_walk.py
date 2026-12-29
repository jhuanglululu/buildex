"""`buildex walk`: whether a player on foot gets from one place of a capture to others, where they
get to at all, and from where they don't get back."""
import heapq
import math
from collections import deque

from . import _views
from ._communication import normalized
from ._history import _session
from ._loaded import Loaded, is_custom
from ._worktree import _box, _count
from .errors import BuildexError
from .regions import _shown_on

EYES = 1.62
TALL = 1.8
SIDE = 0.3                  # half a player's width
STEP = 0.6                  # what a player walks up without a jump
JUMP = 1.25
DROP = 3                    # blocks a player falls without being hurt
DEADLY = 23
NEAR = 2                    # how far a place given may be from where one stands
JUMP_COST = 20              # steps of detour a jump is worth
TINY = 1e-4
ALL_ROUND = {"north": (0, -1), "east": (1, 0), "south": (0, 1), "west": (-1, 0)}
BURNS = {"lava", "fire", "soul_fire"}
# The cells above and below the feet that one move can touch.
UNDER, OVER = 5, 5


def walk(capture, start, goals):
    """Print for each goal how far it is or where the way ends; returns 1 when one is not
    reached. Places are the names of views, or eye positions."""
    ground = _Ground(Loaded(capture))
    first = ground.stand(*start)
    wanted = {goal[0]: ground.stand(*goal) for goal in goals}
    came = _explore(ground, first, set(wanted.values()))
    status = 0
    for name, goal in wanted.items():
        found = goal if goal in came else None
        status |= _answer(ground, came, f"{start[0]} -> {name}", found, goal, goal)
    return status


def walk_to_tags(capture, start, tags):
    """The same with every region that has any of the tags as a goal."""
    import numpy as np
    loaded = Loaded(capture)
    branch = loaded.manifest.get("branch") or "main"
    regions = [region for region in _shown_on(_session(lambda client: client.region_list()), branch)
               if not f"{region['name']}.".startswith("last_change.")]
    wanted = [region for region in regions if set(tags) & set(region.get("tags") or ())]
    if not wanted:
        known = ", ".join(sorted({tag for region in regions for tag in region.get("tags") or ()}))
        raise BuildexError(f"No region on {branch} has the tag {' or '.join(tags)}; "
                           f"tags: {known or 'none'}.")
    ground = _Ground(loaded)
    came = _explore(ground, ground.stand(*start))
    places = list(came)             # the nearest first
    at = np.array(places)
    status = 0
    for region in wanted:
        head = f"{start[0]} -> {region['name']}"
        box = ground.inside(normalized(region["box"]))
        if box is None:
            status = 1
            print(f"{head}  outside the capture")
            continue
        # The lowest and highest place in the box.
        low, high = (box[0], box[2], box[1]), (box[3], box[5], box[4] + 1 - TINY)
        there = ((at >= low) & (at <= high)).all(1)
        if not there.any() and not ground.stands_in(box):
            there = _beside(at, box)
        found = places[int(there.argmax())] if there.any() else None
        status |= _answer(ground, came, head, found, low, high)
    return status


def explore(capture, start, limit):
    """Print how many places can be reached, where the way gets to the edge of the capture, and the
    places without a way back; returns 1 when there are any of these."""
    ground = _Ground(Loaded(capture))
    first = ground.stand(*start)
    ways = {first: []}
    queue = deque([first])
    while queue:
        place = queue.popleft()
        ways[place] = [near for near, _ in ground.near(place, falls=True)]
        for near in ways[place]:
            if near not in ways:
                ways[near] = []
                queue.append(near)
    back = {place: [] for place in ways}
    for place, nears in ways.items():
        for near in nears:
            back[near].append(place)
    home = _joined(first, back.__getitem__, set(ways))
    lost = {place: None for place in ways if place not in home}     # in the order they were reached
    groups, left = [], set(lost)
    for place in lost:
        if place in left:
            groups.append((place, _joined(place, lambda at: ways[at] + back[at], left)))
            left -= groups[-1][1]
    print(f"{start[0]}  {_count(len(ways), 'place')} can be reached")
    edge = {}
    for place in ways:
        for side in ground.edges(place):
            edge.setdefault(side, place)
    print("edge of the capture  " + (",  ".join(f"{side} at {ground.text(edge[side])}"
                                                for side in ALL_ROUND if side in edge)
                                     or "not reached"))
    if not lost:
        print("every place has a way back")
        return 0
    print(f"no way back  {_count(len(lost), 'place')} in {_count(len(groups), 'group')}")
    groups.sort(key=lambda group: -len(group[1]))
    for example, group in groups[:limit]:
        print(f"  {_count(len(group), 'place')}  {_box(ground.around(group))}:  "
              f"{ground.text(example)}")
    if len(groups) > limit:
        print(f"  ... (--limit {len(groups)})")
    return 1


def place(words):
    """(name, eye) of a place given on the command line: a view's name, or X Y Z."""
    if len(words) == 1:
        return words[0], _views.get(words[0])["eye"]
    try:
        eye = [float(word) for word in words]
    except ValueError:
        eye = []
    if len(eye) != 3:
        raise BuildexError(f"{' '.join(words)!r} is no place: give the name of a view or X Y Z")
    return " ".join(words), eye


def _joined(first, near, among):
    """The places among some that one gets to from the first, itself included."""
    found, todo = {first}, [first]
    while todo:
        for place in near(todo.pop()):
            if place in among and place not in found:
                found.add(place)
                todo.append(place)
    return found


def _explore(ground, first, goals=None):
    """Every place reached, the nearest first: place -> (the place before it, whether by a jump).
    With goals, ends early once all of them are."""
    came, best = {}, {first: 0}
    queue = [(0, first, None, False)]
    left = set(goals or ())
    while queue and (goals is None or left):
        cost, place, before, jumped = heapq.heappop(queue)
        if place in came:
            continue
        came[place] = (before, jumped)
        left.discard(place)
        for near, jump in ground.near(place):
            total = cost + 1 + JUMP_COST * jump
            if near not in came and total < best.get(near, math.inf):
                best[near] = total
                heapq.heappush(queue, (total, near, place, jump))
    return came


def _retrace(came, goal):
    steps, jumps = [], []
    while goal is not None:
        before, jumped = came[goal]
        if jumped:
            jumps.append(goal)
        if before is not None:
            steps.append(goal)
        goal = before
    return steps, jumps[::-1]


def _answer(ground, came, head, found, low, high):
    """Print the way to the place found, or, when there is none, the places the way ends at nearest
    to the goal, which is all between the places low and high; returns the exit status."""
    if found is not None:
        steps, jumps = _retrace(came, found)
        print(f"{head}  reached  {len(steps)} steps"
              + (f"  {len(jumps)} jump{'' if len(jumps) == 1 else 's'}" if jumps else ""))
        for place in jumps:
            print(f"  jump up to {ground.text(place)}  onto {ground.below(place)}")
        return 0
    print(f"{head}  not reached; {len(came)} places can be")
    for place in _nearest(came, low, high):
        print(f"  ends at {ground.text(place)}: {', '.join(ground.stops(place))}")
    return 1


def _nearest(came, low, high, count=3, apart=4):
    """The reached places nearest to a goal, some way from each other. Height counts more: on
    foot, the room under a place is far from it."""
    import numpy as np
    places = list(came)
    at = np.array(places)
    off = np.maximum(np.maximum(low - at, at - high), 0) * (1, 1, 4)
    chosen = []
    for i in np.lexsort((*at.T[::-1], (off ** 2).sum(1))):
        if all(math.dist(places[i], other) >= apart for other in chosen):
            chosen.append(places[i])
            if len(chosen) == count:
                break
    return chosen


def _beside(at, box):
    """Which places have the player's feet or head in the box or in a cell that shares a face with
    one of its cells."""
    import numpy as np
    feet = np.floor(at[:, 2] + TINY)
    off = [np.maximum(np.maximum(low - cell, cell - high), 0) for low, cell, high in (
        (box[0], at[:, 0], box[3]), (box[2], at[:, 1], box[5]), (box[1] - 1, feet, box[4]))]
    return sum(off) <= 1


class _Ground:
    """The capture as something to walk on. A place is (x, z, feet): a column of the array and
    the height of the feet above the array's bottom."""

    def __init__(self, loaded):
        import numpy as np
        self.loaded = loaded
        self.cells = loaded.cells
        given = loaded.manifest["states"]
        if any("collision" not in given.get(state, {}) for state in loaded.states):
            raise BuildexError(f"The capture {loaded.name} does not say what players collide "
                               f"with; capture it again (the server may need an update).")
        self.shapes = [given[state]["collision"] for state in loaded.states]
        self.trapdoor = [False] * len(self.shapes)
        self.climbable = ["climbable" in tags for tags in loaded.tags]
        for number, (name, tags) in enumerate(zip(loaded.names, loaded.tags)):
            opens = not name.startswith("iron_") and not is_custom(name)
            if opens and ("doors" in tags or "fence_gates" in tags):
                self.shapes[number] = []
            self.trapdoor[number] = opens and "trapdoors" in tags
        self.moves = {}
        # Blocks that are the same to walk on have one number here.
        kinds = {}
        self.kinds = np.array([
            kinds.setdefault((str(shape), climbable, trapdoor, name in BURNS, name == "water"), len(kinds))
            for shape, climbable, trapdoor, name in zip(self.shapes, self.climbable, self.trapdoor,
                                                        loaded.names)], np.uint16)[self.cells]

    # Places ----------------------------------------------------------------------------------

    def stand(self, name, eye):
        """The place a player with these eyes stands at, or falls to. When there is none, the
        nearest height to stand at in the column, if it is not far; the output says so."""
        low, high = self.loaded.low, self.loaded.high
        x, z = math.floor(eye[0]) - low[0], math.floor(eye[2]) - low[2]
        feet = eye[1] - EYES - low[1]
        if not (0 <= x < self.cells.shape[0] and 0 <= z < self.cells.shape[2]
                and 0 <= feet < self.cells.shape[1]):
            raise BuildexError(f"{name} is outside the capture {self.loaded.name} "
                               f"({' '.join(map(str, low))} .. {' '.join(map(str, high))}).")
        boxes = self._boxes(x, z, 0, self.cells.shape[1])
        tops = [box[4] for box in boxes if _over(box, 0.5, 0.5) and box[4] <= feet + STEP]
        hit = _hit(boxes, 0.5, 0.5, max(tops)) if tops else None
        if tops and not hit:
            return x, z, round(max(tops), 4)
        near = min(self._heights(x, z, boxes), key=lambda height: abs(height - feet), default=None)
        if near is not None and abs(near - feet) <= NEAR + TINY:
            print(f"{name}  taken as {self.text((x, z, near))}, the nearest height to stand at")
            return x, z, near
        wrong = (f"A player cannot stand at {name}: {self._name(x, z, hit[6])} is in the way."
                 if hit else f"There is nothing to stand on below {name} in the capture.")
        if near is not None:
            wrong += (f" The nearest height to stand at there is {near + low[1]:g}, with the eyes "
                      f"at {round(near + low[1] + EYES, 4):g}.")
        raise BuildexError(wrong)

    def _heights(self, x, z, boxes):
        """The heights in a column, whose boxes these are, where a player has room to stand."""
        tops = sorted({round(box[4], 4) for box in boxes if _over(box, 0.5, 0.5)})
        return [top for top in tops
                if not _hit(boxes, 0.5, 0.5, top) and self._harms(x, z, top) is None]

    def inside(self, box):
        """The part of a box of the world that is in the capture, as cells of the array; or None."""
        low, high = self.loaded.low, self.loaded.high
        box = ([max(a, b) - b for a, b in zip(box[:3], low)]
               + [min(a, b) - c for a, b, c in zip(box[3:], high, low)])
        return box if all(a <= b for a, b in zip(box[:3], box[3:])) else None

    def stands_in(self, box):
        """Whether a player can stand anywhere with the feet in a box of cells."""
        import numpy as np
        x1, y1, z1, x2, y2, z2 = box
        solid = np.array([bool(shape) for shape in self.shapes])[
            self.cells[x1:x2 + 1, max(y1 - 2, 0):y2 + 1, z1:z2 + 1]]
        for x, z in np.argwhere(solid.any(1)).tolist():
            x, z = x + x1, z + z1
            boxes = self._boxes(x, z, y1 - 2, y2 + 3)
            if any(y1 <= height + TINY and height < y2 + 1 - TINY
                   for height in self._heights(x, z, boxes)):
                return True
        return False

    def edges(self, place):
        """The sides on which a place is at the edge of the capture."""
        x, z, _ = place
        return [side for side, (dx, dz) in ALL_ROUND.items()
                if not (0 <= x + dx < self.cells.shape[0] and 0 <= z + dz < self.cells.shape[2])]

    def around(self, places):
        """The box in the world of the blocks the feet are in at these places."""
        cells = [(x, math.floor(feet + TINY), z) for x, z, feet in places]
        return [n for pick in (min, max) for n in self.loaded.at(map(pick, zip(*cells)))]

    def near(self, place, falls=False):
        """(place, whether by a jump) for everywhere one move leads; with falls, also a fall of
        more than DROP blocks that doesn't kill."""
        for side in ALL_ROUND:
            found, jump = self.move(place, side, falls)
            if found is not None:
                yield found, jump
        x, z, feet = place
        for to in self._climb(x, z, feet):
            yield (x, z, to), False

    def stops(self, place):
        """What is in the way on every side of a place that leads nowhere, and up a ladder."""
        x, z, feet = place
        found = [(side, self.move(place, side)) for side in ALL_ROUND]
        lines = [f"{side} {what}" for side, (to, what) in found if to is None]
        here = math.floor(feet + TINY)
        if self._rung(x, here, z):
            hit = self._climb_hit(x, z, here + 1)
            if hit:
                lines.append(f"up {self._name(x, z, hit[6])}")
        return lines or ["open ground all round"]

    def text(self, place):
        """A place in world coordinates, the feet's height as on the F3 screen."""
        x, z, feet = place
        return f"{x + self.loaded.low[0]} {feet + self.loaded.low[1]:g} {z + self.loaded.low[2]}"

    def below(self, place):
        x, z, feet = place
        tops = [box for box in self._boxes(x, z, math.floor(feet) - 2, math.ceil(feet))
                if _over(box, 0.5, 0.5) and abs(box[4] - feet) < TINY]
        return self.loaded.names[self.cells[x, tops[0][6], z]] if tops else "a ladder"

    # Moves -----------------------------------------------------------------------------------

    def move(self, place, side, falls=False):
        """(the place one block toward side, whether by a jump), or (None, what stops it)."""
        x, z, feet = place
        dx, dz = ALL_ROUND[side]
        if not (0 <= x + dx < self.cells.shape[0] and 0 <= z + dz < self.cells.shape[2]):
            return None, "the edge of the capture"
        # The same blocks around the feet always give the same answer.
        base = math.floor(feet + TINY)
        around = slice(max(base - UNDER, 0), base + OVER)
        key = (side, round(feet - base, 4), min(base, UNDER), self.kinds[x, around, z].tobytes(),
               self.kinds[x + dx, around, z + dz].tobytes())
        if key not in self.moves:
            self.moves[key] = self._move(x, z, feet, dx, dz, base)
        kind, value = self.moves[key]
        if kind == "to" or kind == "jump":
            return (x + dx, z + dz, round(base + value, 4)), kind == "jump"
        if kind == "drop":
            landing = self._fall(x + dx, z + dz, base + value) if falls else None
            return (None, "a drop") if landing is None else ((x + dx, z + dz, landing), False)
        at = (x + dx * value[0], base + value[1], z + dz * value[0])
        return None, f"{self.loaded.names[self.cells[at]]} at {' '.join(map(str, self.loaded.at(at)))}"

    def _move(self, x, z, feet, dx, dz, base):
        boxes = self._boxes(x, z, base - UNDER, base + OVER)
        boxes += [(b[0] + dx, b[1], b[2] + dz, b[3] + dx, b[4], b[5] + dz, b[6], 1)
                  for b in self._boxes(x + dx, z + dz, base - UNDER, base + OVER)]
        walked = self._cross(boxes, feet, dx, dz, STEP)
        kind = "to"
        # A jump needs ground under the feet; a ladder gives none.
        if walked[0] is None and any(_over(box, 0.5, 0.5) and abs(box[4] - feet) < TINY
                                     for box in boxes):
            jumped = self._cross(boxes, feet, dx, dz, JUMP)
            # Room for the head before the jump, too.
            if jumped[0] is not None and not _hit(boxes, 0.5, 0.5, feet, jumped[0] - feet):
                walked, kind = jumped, "jump"
        if walked[0] is None:
            hit = walked[1]
            return "stop", (hit[7], hit[6] - base)
        height = walked[0]
        nx, nz = x + dx, z + dz
        if self._harms(nx, nz, height):
            return "stop", (1, self._harms(nx, nz, height) - base)
        tops = [box[4] for box in boxes if _over(box, 0.5 + dx, 0.5 + dz) and box[4] <= height + TINY]
        landing = max(tops, default=-math.inf)
        if height - landing > TINY and self._holds(nx, nz, height):
            landing = height
        if height - landing > DROP:
            return "drop", height - base
        harm = self._harms(nx, nz, landing)
        if harm is not None:
            return "stop", (1, harm - base)
        return kind, landing - base

    def _fall(self, x, z, feet):
        """The height a player lands at who falls down a column and lives; or None."""
        boxes = self._boxes(x, z, math.floor(feet) - DEADLY - 1, math.ceil(feet))
        landing = max((box[4] for box in boxes if _over(box, 0.5, 0.5) and box[4] <= feet + TINY),
                      default=-math.inf)
        if feet - landing > DEADLY - TINY or self._harms(x, z, landing) is not None:
            return None
        passed = self.cells[x, math.floor(landing + TINY):math.floor(feet + TINY), z]
        return (None if any(self.loaded.names[state] in BURNS for state in passed.tolist())
                else round(landing, 4))

    def _cross(self, boxes, feet, dx, dz, reach):
        """Slide the player from one column's center to the next, up what is within reach;
        (height at the end, None), or (None, the box in the way)."""
        for i in range(1, 9):
            cx, cz = 0.5 + dx * i / 8, 0.5 + dz * i / 8
            tops = [box[4] for box in boxes if _over(box, cx, cz) and feet < box[4] <= feet + reach]
            rise = max(tops, default=feet)
            hit = _hit(boxes, cx, cz, rise)
            if hit:
                return None, hit
            if rise > feet + STEP:
                reach = STEP            # one jump for one move
            feet = rise
            lower = [box[4] for box in boxes if _over(box, cx, cz) and box[4] <= feet + TINY]
            if lower and feet - max(lower) <= STEP:
                feet = max(lower)       # down a stair
        return feet, None

    def _climb(self, x, z, feet):
        """The heights a ladder or the like leads to from here."""
        here = math.floor(feet + TINY)
        if self._rung(x, here, z) and not self._climb_hit(x, z, here + 1):
            yield float(here + 1)
        under = math.ceil(feet - TINY) - 1
        if self._rung(x, under, z) and not self._climb_hit(x, z, under):
            yield float(under)

    def _rung(self, x, y, z):
        """Whether a player can climb there: a ladder or the like, or the trapdoor above one,
        which is a rung once it is open."""
        return (self._is(self.climbable, x, y, z)
                or self._is(self.trapdoor, x, y, z) and self._is(self.climbable, x, y - 1, z))

    def _climb_hit(self, x, z, feet):
        """The box in the way of a player on a ladder, whose trapdoor is open; or None."""
        boxes = self._boxes(x, z, feet - 2, feet + 3)
        return _hit([box for box in boxes if not self._is(self.trapdoor, x, box[6], z)],
                        0.5, 0.5, feet)

    def _holds(self, x, z, feet):
        """Whether there is a ladder to hold on to at the feet or right under them."""
        y = math.floor(feet + TINY)
        return self._rung(x, y, z) or self._rung(x, y - 1, z)

    def _harms(self, x, z, feet):
        """The height of the cell of the body that burns, or of water over the head; or None."""
        if feet == -math.inf:
            return None
        for y in range(math.floor(feet + TINY), math.floor(feet + TALL) + 1):
            if 0 <= y < self.cells.shape[1]:
                name = self.loaded.names[self.cells[x, y, z]]
                if name in BURNS or name == "water" and y > feet + 1 - TINY:
                    return y
        return None

    def _is(self, table, x, y, z):
        return 0 <= y < self.cells.shape[1] and table[self.cells[x, y, z]]

    def _name(self, x, z, y):
        return (f"{self.loaded.names[self.cells[x, y, z]]} at "
                + " ".join(map(str, self.loaded.at((x, y, z)))))

    def _boxes(self, x, z, low, high):
        """The collision boxes of a column as (x1, y1, z1, x2, y2, z2, the block's y, 0)."""
        low = max(low, 0)
        return [(a, b + y, c, d, e + y, f, y, 0)
                for y, state in enumerate(self.cells[x, low:max(high, 0), z].tolist(), low)
                for a, b, c, d, e, f in self.shapes[state]]


def _over(box, x, z):
    """Whether a player centered at x, z is over or under the box."""
    return (box[0] < x + SIDE - TINY and box[3] > x - SIDE + TINY
            and box[2] < z + SIDE - TINY and box[5] > z - SIDE + TINY)


def _hit(boxes, x, z, feet, taller=0.0):
    """The lowest box that a player standing there would be in, or None."""
    inside = [box for box in boxes if _over(box, x, z)
              and box[4] > feet + TINY and box[1] < feet + TALL + taller - TINY]
    return min(inside, key=lambda box: box[1], default=None)
