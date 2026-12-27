"""`buildex walk`: whether a player on foot gets from one place of a capture to others."""
import heapq
import math

from . import _views
from ._loaded import Loaded, is_custom
from .errors import BuildexError

EYES = 1.62
TALL = 1.8
SIDE = 0.3                  # half a player's width
STEP = 0.6                  # what a player walks up without a jump
JUMP = 1.25
DROP = 3                    # blocks a player falls without being hurt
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
        head = f"{start[0]} -> {name}"
        if goal in came:
            steps, jumps = _retrace(came, goal)
            print(f"{head}  reached  {len(steps)} steps"
                  + (f"  {len(jumps)} jump{'' if len(jumps) == 1 else 's'}" if jumps else ""))
            for place in jumps:
                print(f"  jump up to {ground.text(place)}  onto {ground.below(place)}")
        else:
            status = 1
            print(f"{head}  not reached; {len(came)} places can be")
            for place in _nearest(came, goal):
                print(f"  ends at {ground.text(place)}: {', '.join(ground.stops(place))}")
    return status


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


def _explore(ground, first, goals):
    """Every place reached: place -> (the place before it, whether by a jump). Ends early once
    all goals are."""
    came, best = {}, {first: 0}
    queue = [(0, first, None, False)]
    left = set(goals)
    while queue and left:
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


def _nearest(came, goal, count=3, apart=4):
    """The reached places nearest to a goal, some way from each other. Height counts more: on
    foot, the room under a place is far from it."""
    def away(place):
        return math.dist((place[0], place[1], 4 * place[2]), (goal[0], goal[1], 4 * goal[2])), place

    chosen = []
    for place in sorted(came, key=away):
        if all(math.dist(place, other) >= apart for other in chosen):
            chosen.append(place)
            if len(chosen) == count:
                break
    return chosen


class _Ground:
    """The capture as something to walk on. A place is (x, z, feet): a column of the array and
    the height of the feet above the array's bottom."""

    def __init__(self, loaded):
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

    # Places ----------------------------------------------------------------------------------

    def stand(self, name, eye):
        """The place a player with these eyes stands at, or falls to."""
        low, high = self.loaded.low, self.loaded.high
        x, z = math.floor(eye[0]) - low[0], math.floor(eye[2]) - low[2]
        feet = eye[1] - EYES - low[1]
        if not (0 <= x < self.cells.shape[0] and 0 <= z < self.cells.shape[2]
                and 0 <= feet < self.cells.shape[1]):
            raise BuildexError(f"{name} is outside the capture {self.loaded.name} "
                               f"({' '.join(map(str, low))} .. {' '.join(map(str, high))}).")
        boxes = self._boxes(x, z, 0, self.cells.shape[1])
        tops = [box[4] for box in boxes if _over(box, 0.5, 0.5) and box[4] <= feet + STEP]
        if not tops:
            raise BuildexError(f"There is nothing to stand on below {name} in the capture.")
        top = max(tops)
        hit = _hit(boxes, 0.5, 0.5, top)
        if hit:
            raise BuildexError(f"A player cannot stand at {name}: "
                               f"{self._name(x, z, hit[6])} is in the way.")
        return x, z, round(top, 4)

    def near(self, place):
        """(place, whether by a jump) for everywhere one move leads."""
        for side in ALL_ROUND:
            found, jump = self.move(place, side)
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

    def move(self, place, side):
        """(the place one block toward side, whether by a jump), or (None, what stops it)."""
        x, z, feet = place
        dx, dz = ALL_ROUND[side]
        if not (0 <= x + dx < self.cells.shape[0] and 0 <= z + dz < self.cells.shape[2]):
            return None, "the edge of the capture"
        # The same blocks around the feet always give the same answer.
        base = math.floor(feet + TINY)
        around = slice(max(base - UNDER, 0), base + OVER)
        key = (side, round(feet - base, 4), min(base, UNDER), self.cells[x, around, z].tobytes(),
               self.cells[x + dx, around, z + dz].tobytes())
        if key not in self.moves:
            self.moves[key] = self._move(x, z, feet, dx, dz, base)
        kind, value = self.moves[key]
        if kind == "to" or kind == "jump":
            return (x + dx, z + dz, round(base + value, 4)), kind == "jump"
        if kind == "drop":
            return None, "a drop"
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
            return "drop", None
        harm = self._harms(nx, nz, landing)
        if harm is not None:
            return "stop", (1, harm - base)
        return kind, landing - base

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
