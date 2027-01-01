"""The search behind layout.Part.solve(): sizes that rules decide and places of floating parts.

The tree is laid out with its free sizes shared equally first. Only when the rules or a floating
part cannot be satisfied that way are other sizes tried for the parts the rules name, each time
laying out the whole tree again. For one tree, every floating part has a grid with one cell for
each place of its box in the part it was added to. Everything that rules places out clears boxes of
that grid, so a whole obstacle costs one assignment.

Both searches are depth first and jump back over choices that had nothing to do with a failure. A
failure is explained by the set of choices it comes from: nodes whose size was chosen, and numbers
of floating parts."""
from itertools import product

from ._region import Volume, _combine, _moved
from .errors import LayoutError

AXES = ("x", "y", "z")
FAR = 10 ** 7               # beyond every position
LIMIT = 250_000             # steps without a plan before the search stops
TREE_STEPS = 50             # what laying out the tree counts for


class Stopped(Exception):
    """The search took too many steps to go on."""


# Places --------------------------------------------------------------------------------------
# places[x, y, z] is True when the moving boxes, shifted by (x, y, z), are still allowed there.

def _reach(places, moving, fixed):
    """The cells of places where a moving box and a fixed box share positions."""
    cells = []
    for lo, hi, flo, fhi, count in zip(*moving, *fixed, places.shape):
        first, last = max(flo - hi, 0), min(fhi - lo, count - 1)
        if first > last:
            return None
        cells.append(slice(first, last + 1))
    return places[tuple(cells)]


def _clear(places, moving, fixed):
    """Rule out every place where the moving parts overlap the fixed ones. True when that
    changed anything."""
    changed = False
    for m in moving:
        for f in fixed:
            cells = _reach(places, m, f)
            if cells is not None and cells.any():
                cells[...] = False
                changed = True
    return changed


def _keep(places, axis, n):
    """Rule out every place but those at n along the axis."""
    before = places.any()
    here = [slice(None)] * 3
    if 0 <= n < places.shape[axis]:
        here[axis] = slice(0, n)
        places[tuple(here)] = False
        here[axis] = slice(n + 1, None)
        places[tuple(here)] = False
    else:
        places[...] = False
    return bool(before)


def _outside(parts):
    """Every position that is not in the parts."""
    if len(parts) > 1:
        return _combine([[((-FAR,) * 3, (FAR,) * 3)], parts], lambda own: own[0] and not own[1])
    (lo, hi), = parts
    slabs = []
    for i in range(3):
        slabs.append(((-FAR,) * 3, tuple(lo[i] - 1 if k == i else FAR for k in range(3))))
        slabs.append((tuple(hi[i] + 1 if k == i else -FAR for k in range(3)), (FAR,) * 3))
    return [(a, b) for a, b in slabs if all(m <= n for m, n in zip(a, b))]


def _bounds(parts):
    return ([min(lo[i] for lo, _ in parts) for i in range(3)],
            [max(hi[i] for _, hi in parts) for i in range(3)])


def _apply(rule, places, a, b, a_moves):
    """Rule out the places where the rule does not hold between the parts a and b, of which one
    moves."""
    import numpy as np

    if rule.kind == "inside":
        # a must not reach what is outside b; on the other axes b has no end
        b = [tuple(tuple(v if axis in rule.arg else end for axis, v in zip(AXES, corner))
                   for corner, end in zip(part, (-FAR, FAR))) for part in b]
        outside = _outside(b)
        _clear(places, a if a_moves else outside, outside if a_moves else a)
    elif rule.kind in ("level", "centered"):
        (alo, ahi), (blo, bhi) = _bounds(a), _bounds(b)
        if rule.kind == "level":
            i, high = rule.side
            move = (bhi if high else blo)[i] - (ahi if high else alo)[i]
        else:
            i = AXES.index(rule.arg)
            move, odd = divmod(blo[i] + bhi[i] - alo[i] - ahi[i], 2)
            if odd:
                places[...] = False
                return
        _keep(places, i, move if a_moves else -move)
    else:                                                       # touching
        moving, fixed = (a, b) if a_moves else (b, a)
        near = np.zeros_like(places)
        for (lo, hi), f in product(moving, fixed):
            for i in range(3):
                grown = (tuple(v - (k == i) for k, v in enumerate(lo)),
                         tuple(v + (k == i) for k, v in enumerate(hi)))
                cells = _reach(near, grown, f)
                if cells is not None:
                    cells[...] = True
        places &= near
        _clear(places, moving, fixed)


def _ordered(values, align):
    """Coordinates in the order of preference that an align gives."""
    if align == "end":
        return values[::-1]
    if align == "center":
        middle = (len(values) - 1) // 2
        return [v for _, v in sorted(enumerate(values), key=lambda p: (abs(p[0] - middle), p[0]))]
    return values


def _in_order(places, aligns):
    """Every allowed place, the preferred one first: y is chosen first, then z, then x."""
    for y in _ordered(places.any(axis=(0, 2)).nonzero()[0].tolist(), aligns[1]):
        level = places[:, y, :]
        for z in _ordered(level.any(axis=0).nonzero()[0].tolist(), aligns[2]):
            for x in _ordered(level[:, z].nonzero()[0].tolist(), aligns[0]):
                yield x, y, z


# Claimed positions ---------------------------------------------------------------------------

def _claims(node):
    """(solid, open) parts a node and everything below it claim; open positions are planned to
    stay empty and may be shared with other open ones."""
    below = [n for n in node.walk() if n is not node]
    if not any(n.empty or any(n.out.values()) for n in below) and not node.group:
        parts = node.body._parts
        return ((), parts) if node.empty else (parts, ())
    whole = Volume(node.body, *(Volume(*_reaching(c)) for c in node.claiming if not c.overlap))
    opened = node.open
    return (whole - opened)._parts, opened._parts


def _reaching(node):
    return [node.body, *(v for c in node.claiming if not c.overlap for v in _reaching(c))]


def _obstacles(node, entered, free):
    """(node, solid parts, open parts) for everything from node down that may not be passed
    through: all of it but the entered nodes themselves and the nodes in free."""
    if node.overlap or id(node) in free or node.box is None:
        return
    if id(node) not in entered:
        yield (node, *_claims(node))
        return
    for c in node.children:
        if not c.is_space:
            yield from _obstacles(c, entered, free)


def _around(node):
    """The node and every node around it."""
    while node is not None:
        yield node
        node = node.parent


def _shape(node):
    """The node and, for a group, the children that make its shape."""
    yield node
    if node.group:
        for c in node.claiming:
            yield from _shape(c)


# One tree ------------------------------------------------------------------------------------

class _Bound:
    """A rule with its two sides looked up in a tree. floats are the numbers of the floating
    parts its sides belong to. A rule that is off need not hold, but still says what a floating
    part may pass through."""

    def __init__(self, rule, a, b, key, floats, off=False):
        self.rule, self.a, self.b, self.key, self.floats = rule, a, b, key, floats
        self.off = off

    @property
    def text(self):
        b = self.b.label
        more = "" if self.rule.arg in (None, "xyz") else f', "{self.rule.arg}"'
        return f"{self.rule.kind}({self.a.label}, {b}{more})"


class _Option:
    """A floating part in one of the sizes it can have: its allowed places, and the chosen sizes
    they depend on."""

    def __init__(self, size, places, because):
        self.size, self.places, self.because = size, places, because


class _Floating:
    """A floating part in one laid-out tree. Its node is laid out at the minimum corner of the
    part it was added to; its place is a shift from there."""

    def __init__(self, number, node, leaf):
        self.number, self.node, self.leaf = number, node, leaf
        self.host = node.parent
        self.rules = []                 # rules with nothing but this part to place
        self.between = []               # rules with an earlier floating part
        self.entered = set()
        self.free = set()
        self.option = self.shift = None
        self._laid_out, self._problems = None, []
        self._options, self._sizes, self._claimed = [], None, {}
        self.aligns = [node._align(a) for a in AXES]

    def enter(self):
        """Collect what the part may pass through, once its rules are known."""
        named = [b for b in self.rules + self.between if b.rule.kind == "inside"]
        own = [b for b in named if b.rule.arg == "xyz" and self._holds(b.a.node)]
        if not own:
            own = [self.leaf.inside_host(self)]
            self.rules.append(own[0])
        for bound in own:
            if bound.b.node is not None:
                self.entered.update(id(n) for n in _around(bound.b.node))
                self.entered.update(id(n) for n in _shape(bound.b.node))
        self.entered.update(id(n) for n in _around(self.host))
        self.free = {id(b.a.node) for b in named
                     if b.a.node is not None and self._holds(b.b.node)}

    def _holds(self, node):
        return node is not None and any(n is self.node for n in _around(node))

    def lay_out(self, size):
        """Lay the part out in this size at its base. Returns the problems inside it."""
        if size != self._laid_out or self.node.box is None or (
                self.node.box.min != self.host.box.min):
            self._laid_out, self._problems = size, []
            self.node._reset()
            self.node._place(self.host.box.min, size, self._problems)
            self.node._overlaps(self._problems, set())
        return self._problems

    def parts(self, ref, shifted=False):
        """The parts of one side of a rule."""
        parts = ref.volume._parts
        return _moved(parts, self.shift) if shifted and self._holds(ref.node) else parts

    def sizes(self):
        """Every size the part can have, the smallest first."""
        known = [self.node._content(a) for a in AXES]
        room = self.host.box.size
        ranges = [range(1, n + 1) if v is None else (v,) for v, n in zip(known, room)]
        if None not in known:
            return [tuple(known)]
        return sorted(product(*ranges), key=lambda s: (sum(s), s[1], s[2], s[0]))

    def options(self):
        """The sizes that have a place with the tree alone in the way, the smallest first."""
        if self._sizes is None:
            self._sizes = iter(self.sizes())
            self.because = set(self.leaf.depends(self.host))
            for bound in self.rules:
                for ref in (bound.a, bound.b):
                    if ref.node is not None and not self._holds(ref.node):
                        self.because |= self.leaf.depends(ref.node)
        yield from self._options
        for size in self._sizes:
            self.leaf.search.step()
            if self.lay_out(size):
                continue
            places = self.allowed(self.rules)
            if not places.any():
                continue
            because = set(self.because)
            solid, opened = _claims(self.node)
            for node, *claims in self.leaf.obstacles(self):
                if self._avoid(places, (solid, opened), claims):
                    because |= self.leaf.depends(node)
            if places.any():
                self._options.append(_Option(size, places, because))
                yield self._options[-1]
            else:
                self.because |= because

    @staticmethod
    def _avoid(places, own, other):
        (solid, opened), (other_solid, other_open) = own, other
        changed = _clear(places, solid, other_solid)
        changed |= _clear(places, solid, other_open)
        return _clear(places, opened, other_solid) or changed

    def allowed(self, rules, offsets=True):
        """The places within the host in the size laid out now that satisfy the rules."""
        import numpy as np

        room = [max(n - own + 1, 0) for n, own in zip(self.host.box.size, self.node.size)]
        places = np.ones(room, dtype=bool)
        if offsets:
            for i, align in enumerate(self.aligns):
                if isinstance(align, int):
                    _keep(places, i, self.host.inner.min[i] + align - self.host.box.min[i])
        for bound in rules:
            self.leaf.search.step()
            self.restrict(places, bound)
        return places

    def restrict(self, places, bound, other=None):
        """Rule out the places where a rule does not hold. other is the floating part, already
        placed, on its other side."""
        if bound.off:
            return
        moves = [self._holds(ref.node) for ref in (bound.a, bound.b)]
        if all(moves):
            if bound.rule._problem(bound.a, bound.b):
                places[...] = False
            return
        a, b = (ref.volume._parts if moving or other is None else other.parts(ref, True)
                for ref, moving in zip((bound.a, bound.b), moves))
        if not a or not b:
            places[...] = False
            return
        _apply(bound.rule, places, a, b, moves[0])

    def restrict_by(self, places, other):
        """Rule out the places that another floating part, already placed, does not leave. True
        when that changed anything."""
        self.leaf.search.step()
        before = places.sum()
        for bound in self.between + other.between:
            if bound.floats == {self.number, other.number}:
                self.restrict(places, bound, other)
        mine = self.in_the_way_of(other)
        for claims in other.in_the_way_of(self):
            claims = [_moved(parts, other.shift) for parts in claims]
            for own in mine:
                self._avoid(places, own, claims)
        return places.sum() != before

    def in_the_way_of(self, other):
        """What this part, at its base, puts in the way of another floating part."""
        key = (self.node.size, other.number)
        if key not in self._claimed:
            self._claimed[key] = [claims for _, *claims in
                                  _obstacles(self.node, other.entered, other.free)]
        return self._claimed[key]

    def put(self, option, shift):
        self.lay_out(option.size)
        self.option, self.shift = option, shift


class _Leaf:
    """The tree laid out with one choice of sizes: what fails in it, and the plans it allows."""

    def __init__(self, search):
        self.search = search
        root = search.root
        search.step(TREE_STEPS)
        search.lay_out()
        self._depends = {}
        self.problems = list(search.errors)
        self.failed = []                            # rules between parts of the tree
        self.floats = []
        if self.problems:
            return
        root._overlaps(self.problems, set())
        if self.problems:
            return
        for node in root.walk():
            if node.floating and node.path not in search.skip:
                if node.parent.box is None:
                    self.problems.append(f"{node.path}: {node.parent.path} is empty, so nothing "
                                         f"can be placed in it.")
                    return
                self.floats.append(_Floating(len(self.floats), node, self))
        self._bind(root)

    def _bind(self, root):
        number = {id(n): f.number for f in self.floats for n in f.node.walk()}
        skipped = {id(n) for top in root.walk() if top.floating and top.path in self.search.skip
                   for n in top.walk()}
        self.bound = []
        for node in root.walk():
            for i, rule in enumerate(node.part._rules):
                key = (node.path, i)
                try:
                    refs = self.search.refs(rule, node)
                except LayoutError as e:
                    self.problems.append(str(e))
                    continue
                if any(id(ref.node) in skipped for ref in refs):
                    continue
                floats = {number[id(ref.node)] for ref in refs if id(ref.node) in number}
                self.bound.append(_Bound(rule, *refs, key, floats,
                                         key in self.search.skip))
        if self.problems:
            return
        for bound in self.bound:
            if not bound.floats:
                problem = None if bound.off else bound.rule._problem(bound.a, bound.b)
                if problem:
                    self.failed.append((bound, problem))
                continue
            owner = self.floats[max(bound.floats)]
            (owner.rules if len(bound.floats) == 1 else owner.between).append(bound)
        for f in self.floats:
            f.enter()
        # a rule between two floating parts may let the earlier one into the later one
        for f in self.floats:
            for bound in f.between:
                if bound.rule.kind == "inside":
                    other = self.floats[min(bound.floats)]
                    if other._holds(bound.a.node):
                        other.entered.update(id(n) for n in _around(bound.b.node))
                        other.entered.update(id(n) for n in _shape(bound.b.node))

    def inside_host(self, f):
        """The rule of a floating part that names no part to be in: inside the one it is in."""
        rule = self.search.inside(f.node.part, f.host.part)
        return _Bound(rule, self.search.ref(f.node.path, f.node),
                      self.search.ref(f.host.path, f.host, True), None, {f.number})

    def obstacles(self, f):
        """What the tree puts in the way of a floating part."""
        return _obstacles(self.search.root, f.entered, f.free)

    def depends(self, node):
        """The chosen sizes that the size and place of a node in the tree come from."""
        if id(node) not in self._depends:
            self._depends[id(node)] = self.search.depends(node)
        return self._depends[id(node)]

    def conflict(self):
        """The chosen sizes that one failure of the tree itself comes from, or None."""
        sets = [set().union(*(self.search.involved(n) for n in getattr(p, "nodes", ())))
                for p in self.problems]
        sets += [set().union(*(self.depends(ref.node) for ref in (b.a, b.b)
                               if ref.node is not None)) for b, _ in self.failed]
        # the one that leads back furthest
        return min(sets, key=lambda s: max(map(self.search.order.get, s), default=-1),
                   default=None)

    def plans(self):
        """Yield every plan of this tree. Returns the chosen sizes that a failure comes from."""
        failure = self.conflict()
        if failure is not None:
            return failure
        # what failed in the last tree is likely to fail again
        for f in sorted(self.floats, key=lambda f: f.node.path != self.search.suspect):
            if next(f.options(), None) is None:
                self.search.suspect = f.node.path
                return f.because
        return (yield from self._place(0))

    def _place(self, k):
        search = self.search
        if k == len(self.floats):
            search.found += 1
            search.steps = 0
            yield self
            return set()
        f = self.floats[k]
        conflict, start = set(), search.found
        for option in f.options():
            f.lay_out(option.size)
            places = option.places.copy()
            culprits = set(option.because)
            for other in self.floats[:k]:
                if f.restrict_by(places, other):
                    culprits.add(other.number)
            for shift in _in_order(places, f.aligns):
                search.step()
                f.put(option, shift)
                before = search.found
                below = yield from self._place(k + 1)
                if search.found == before and k not in below:
                    return below
                conflict |= below - {k}
            conflict |= culprits
            if search.found != start:
                break                               # a larger size is not another plan
        return conflict | f.because

    def result(self):
        """The plan with every floating part at its place."""
        for f in self.floats:
            corner = tuple(a + b for a, b in zip(f.host.box.min, f.shift))
            f.node._reset()
            f.node._place(corner, f.option.size, [])
        for node in self.search.root.walk():
            node._bounds = None
        solved = self.search.root._freeze()
        for f in self.floats:
            f.lay_out(f.option.size)
        return solved

    def alternatives(self, f):
        """The places of one floating part while the others stay."""
        places = f.option.places.copy()
        for other in self.floats:
            if other is not f:
                f.restrict_by(places, other)
        return [tuple(a + b for a, b in zip(f.host.box.min, shift))
                for shift in _in_order(places, f.aligns)]


# Sizes ---------------------------------------------------------------------------------------

class Search:
    """One search over a tree of nodes. skip holds rules, as (path, index), and the paths of
    floating parts to leave out. sizes, by path, fixes the free sizes that rules decide. inside
    and ref make the rule and the side of one that layout.py defines."""

    def __init__(self, root, at, size, inside, ref, skip=frozenset(), limit=LIMIT,
                 sizes=None):
        self.root, self.at, self.size = root, tuple(at), tuple(size)
        self.inside, self.ref = inside, ref
        self.skip, self.limit = skip, limit
        self.steps = self.found = 0
        self.sizes = sizes
        self.tried = 0                              # trees laid out with chosen sizes
        self.known = {}                             # the sides of rules that were looked up
        self.suspect = None                         # the floating part that failed last
        self.order = {}                             # node whose size rules decide -> its number
        self.sharing = {}                           # id of its parent -> (free children, sized)
        for node in root.walk():
            node.chosen = None
        self._check()
        self._name_sizes()
        for node in self.order:
            node.chosen = (sizes or {}).get(node.path)

    def _check(self):
        problems = []
        for node in self.root.walk():
            if not node.floating:
                continue
            if any(n.floating for n in _around(node.parent)):
                problems.append(f"{node.path}: a floating part cannot be in another one. Add it "
                                f"to a part of the tree and relate the two with a rule.")
            problems += [f"{node.path}: unknown align {a!r}; valid: start, center, end, or an "
                         f"int offset in a dict per axis."
                         for a in dict.fromkeys(map(node._align, AXES))
                         if not isinstance(a, int) and a not in ("start", "center", "end")]
        if problems:
            raise LayoutError(problems)

    def step(self, n=1):
        self.steps += n
        if self.steps > self.limit:
            raise Stopped

    def refs(self, rule, node):
        """The two sides of a rule. Nodes outside rows stay the same from tree to tree."""
        key = (id(rule), id(node))
        if key not in self.known:
            refs = rule._refs(node, self.root.frame)
            if any(n.is_row for end in (node, *(ref.node for ref in refs)) for n in _around(end)):
                return refs
            self.known[key] = refs
        return self.known[key]

    def lay_out(self):
        self.errors = list(self.root.reported)
        self.root._reset()
        self.root._place(self.at, self.size, self.errors)

    def plans(self):
        """Yield the leaf of every plan, the preferred one first."""
        failure = yield from _Leaf(self).plans()
        if failure and not self.found and self.sizes is None:
            yield from self._sizes(list(self.order), 0)

    def _name_sizes(self):
        """Find the free sizes that rules decide: those of the parts they name and of the parts
        around those, where they share what is left along their parent's axis. Parts in a row
        are equal, so their sizes are not decided."""
        self.lay_out()
        nodes = []
        for node in self.root.walk():
            for rule in node.part._rules:
                try:
                    refs = rule._refs(node, self.root.frame)
                except LayoutError:
                    continue                        # reported when the tree is solved
                nodes += [n for ref in refs for n in _around(ref.node)]
        named = {id(n) for n in nodes}
        self.root._reset()
        for node in self.root.walk():
            parent = node.parent
            if parent is None or node.floating or parent.axis is None:
                continue
            if any(n.is_row for n in _around(parent)) or id(node) not in named:
                continue
            if node._slot(parent.axis) is None:
                self.order[node] = len(self.order)
                if id(parent) not in self.sharing:
                    slots = [c._slot(parent.axis) for c in parent.children]
                    self.sharing[id(parent)] = (
                        [c for c, n in zip(parent.children, slots) if n is None],
                        sum(n for n in slots if n is not None)
                        + parent.gap * (len(slots) - 1))

    def depends(self, node):
        found = set()
        while node is not None and node.parent is not None:
            parent = node.parent
            if id(parent) in self.sharing and not node.floating:
                free, _ = self.sharing[id(parent)]
                chosen = [c for c in free if c in self.order]
                index = parent.children.index(node)
                before = [c for c in parent.children[:index + 1] if c in free]
                # the last chosen size follows from the others, as the unnamed ones do
                rest = [c for c in before if c not in self.order] or (
                    len(chosen) == len(free) and chosen[-1] in before)
                found.update(chosen if rest else before)
            node = parent
        return found

    def involved(self, node):
        """The chosen sizes that a problem of a node can come from: its own and its children's."""
        found = self.depends(node)
        if id(node) in self.sharing:
            found |= {c for c in self.sharing[id(node)][0] if c in self.order}
        return found

    def _values(self, node):
        """The sizes to try for a node, the nearest to an equal share first, with the sizes
        chosen so far."""
        parent = node.parent
        free, sized = self.sharing[id(parent)]
        if parent.inner is None:
            return []
        i = AXES.index(parent.axis)
        rest = parent.inner.size[i] - sized - sum(c.chosen for c in free if c.chosen is not None)
        later = [c for c in free if c in self.order and c.chosen is None and c is not node]
        others = [c for c in free if c not in self.order]
        most = rest - len(later) - sum(not c.is_space for c in others)
        if not later and not others:
            return [rest] if rest >= 1 else []
        values = range(1, most + 1)
        if not later:
            values = [v for v in values if (rest - v) % len(others) == 0]
        target = rest // (1 + len(later) + len(others))
        return sorted(values, key=lambda v: (abs(v - target), v))

    def _sizes(self, nodes, k):
        if k == len(nodes):
            self.tried += 1
            return (yield from _Leaf(self).plans())
        node = nodes[k]
        self.step(TREE_STEPS)
        self.lay_out()
        conflict = self.depends(node.parent) | {
            c for c in self.sharing[id(node.parent)][0] if c.chosen is not None}
        try:
            for value in self._values(node):
                node.chosen = value
                before = self.found
                below = yield from self._sizes(nodes, k + 1)
                if self.found == before and node not in below:
                    return below
                conflict |= below - {node}
        finally:
            node.chosen = None
        return conflict


# Results -------------------------------------------------------------------------------------

def solve(make, unique, others):
    """The preferred plan. make(skip, limit) starts a search; others is the iterable of every
    plan that the error for unique carries."""
    search = make()
    plans = search.plans()
    try:
        leaf = next(plans, None)
        if leaf is None:
            raise LayoutError(_explain(search, make))
        plan = leaf.result()
        if not unique:
            return plan
        open_places = [(f.node.path, places) for f in leaf.floats
                       if len(places := leaf.alternatives(f)) > 1]
        here = {f.node.path: f.shift for f in leaf.floats}
        other = next(plans, None)
        if other is None:
            return plan
        told = [f"{path} can be at {_spread(places)}" for path, places in open_places]
        if len(told) > 4:
            told[4:] = [f"{len(told) - 4} more parts have several places"]
        told = told or [f"{f.node.path} can be elsewhere" for f in other.floats
                        if here.get(f.node.path) != f.shift] or ["some sizes can differ"]
    except Stopped:
        raise LayoutError(_stopped(make)) from None
    raise LayoutError(f"{search.root.path}: more than one plan satisfies the rules: "
                      f"{'; '.join(told)}. Add a rule, or use one of the plans in .plans.",
                      plans=others)


def every(make):
    """Every plan of the search that make() starts, solved."""
    try:
        for leaf in make().plans():
            yield leaf.result()
    except Stopped:
        raise LayoutError(_stopped(make)) from None


def _spread(places):
    """Places as text: the values of each axis on which they differ."""
    told = []
    for axis, values in zip(AXES, (sorted(set(v)) for v in zip(*places))):
        if len(values) == 1:
            continue
        if len(values) > 4 and values[-1] - values[0] == len(values) - 1:
            told.append(f"{axis}={values[0]}..{values[-1]}")
        elif len(values) > 4:
            told.append(f"{len(values)} values of {axis} from {values[0]} to {values[-1]}")
        else:
            told.append(f"{axis}={_or(values)}")
    return " and ".join(told)


def _or(names):
    names = list(dict.fromkeys(map(str, names)))
    return names[0] if len(names) == 1 else f"{', '.join(names[:-1])} or {names[-1]}"


def _stopped(make):
    search = make(limit=float("inf"))
    leaf = _first(search)
    sizes = sorted(((int(f.option.places.sum()), f.node.path) for f in leaf.floats
                    if f.option is not None), reverse=True)
    most = ", ".join(f"{path} ({n})" for n, path in sizes[:4])
    problems = [f"{search.root.path}: stopped after {LIMIT} steps. There may be a plan that was "
                f"not found." + (f" The parts with the most places are {most}." if most else "")
                + " Decide more of them with level, centered, align or a size."]
    shared = [p for _, p in leaf.failed] + [_why(f) for f in leaf.floats if f.option is None]
    return problems + [f"With the free sizes nearest to equal: {p}" for p in shared]


def _first(search):
    """The tree with its free sizes shared as equally as they can be, or with the sizes the
    search is fixed to, and the first option of every part."""
    leaf = _Leaf(search)
    if leaf.problems and leaf.conflict() and not search.sizes:
        for node in search.order:
            search.lay_out()
            node.chosen = next(iter(search._values(node)), None)
        leaf = _Leaf(search)
    if not leaf.problems:
        for f in leaf.floats:
            f.option = next(f.options(), None)
    return leaf


def _explain(search, make):
    """The problems of a tree without a plan. They are those of the sizes nearest to equal
    shares that satisfy the rules between parts of the tree."""
    others = []
    if search.tried > 1:
        others = [f"{search.root.path}: other sizes of the free parts do not give a plan either."]
    search = make(limit=float("inf"))
    leaf = _first(search)
    if leaf.problems:
        return dict.fromkeys(leaf.problems)
    floats = [f.node.path for f in leaf.floats]
    sizes = {node.path: node.chosen for node in search.order}
    if leaf.failed:
        found = None
        if search.order:
            found = _try(make, floats, LIMIT // 10)
        if found is None:
            return _conflicting(leaf, make, floats) if search.order else [
                *(p for _, p in leaf.failed), *(_why(f) for f in leaf.floats if f.option is None)]
        sizes = found

    def fixed(skip=(), limit=LIMIT // 20):
        return make(frozenset(skip), limit, sizes)

    search = fixed(limit=float("inf"))
    leaf = _first(search)
    alone = [_why(f) for f in leaf.floats if f.option is None]
    if alone:
        return [*alone, *others]
    between = [(b.text, {leaf.floats[n].node.path for n in b.floats}) for b in leaf.bound
               if len(b.floats) > 1]
    parts = _needed(floats, lambda skip: _fails(fixed(skip)))
    texts = [text for text, ends in between if ends <= set(parts)]
    return [f"{' and '.join(parts)} each have a place, but not together"
            f"{_listed(texts) if texts else '.'}", *others]


def _try(make, skip, limit):
    """The sizes of the first plan that leaves out the rules and floating parts in skip, or
    None when there is none or it takes too long to find."""
    search = make(frozenset(skip), limit)
    try:
        for _ in search.plans():
            return {node.path: node.chosen for node in search.order}
    except Stopped:
        pass
    return None


def _fails(search):
    """True when a search is known to have no plan."""
    try:
        return next(search.plans(), None) is None
    except Stopped:
        return False


def _conflicting(leaf, make, floats):
    """The problem of rules between parts of the tree that no sizes satisfy."""
    rules = {b.key: b.text for b in leaf.bound if not b.floats}
    core = _needed(list(rules), lambda skip: _fails(make(skip | set(floats), LIMIT // 50)))
    failed = {b.key: problem for b, problem in leaf.failed}
    if len(core) == 1 and core[0] in failed:
        return [failed[core[0]]]
    return [f"{leaf.search.root.path}: no sizes satisfy these rules together"
            f"{_listed(rules[key] for key in core)}"]


def _listed(lines):
    return ":" + "".join(f"\n  {line}" for line in lines)


def _needed(items, fails):
    """The items without which fails(the others) no longer holds: first in large pieces, then
    one by one."""
    left, size = list(items), max(len(items) // 2, 1)
    while True:
        i = 0
        while i < len(left):
            fewer = left[:i] + left[i + size:]
            if fails(frozenset(set(items) - set(fewer))):
                left = fewer
            else:
                i += size
        if size == 1:
            return left
        size = max(size // 2, 1)


def _why(f):
    """Why a floating part has no place in a tree, whatever else is placed."""
    path, host = f.node.path, f.host
    sizes, problems = [], None
    for size in f.sizes():
        errors = f.lay_out(size)
        if not errors:
            sizes.append(size)
        elif problems is None or len(errors) < len(problems):
            problems = errors
    if not sizes:
        return "\n".join(dict.fromkeys(problems))
    small = [s for s in sizes if all(n <= m for n, m in zip(s, host.box.size))]
    if not small:
        return (f"{path}: needs {'x'.join(map(str, sizes[0]))} positions but {host.path} is "
                f"{'x'.join(map(str, host.box.size))}.")

    def first(rules, offsets):
        """The first size with a place, and its places."""
        for size in small:
            f.lay_out(size)
            places = f.allowed(rules, offsets)
            if places.any():
                return places
        return None

    offsets = any(isinstance(a, int) for a in f.aligns)
    places = first(f.rules, offsets)
    if places is None:
        rules = list(f.rules)
        for bound in f.rules:
            fewer = [b for b in rules if b is not bound]
            if first(fewer, offsets) is None:
                rules = fewer
        lines = [b.text for b in rules]
        if offsets and first(rules, False) is not None:
            lines.append(f"align={f.node.align!r} of {path}")
        together = "this rule" if len(lines) == 1 else "these rules together"
        return f"{path}: no place in {host.path} satisfies {together}{_listed(lines)}"
    count = int(places.sum())
    own, blocking = _claims(f.node), []
    for node, *claims in f.leaf.obstacles(f):
        if f._avoid(places, own, claims):
            blocking.append(node.path)
    those = ("1 place satisfies its rules, and it overlaps" if count == 1 else
             f"{count} places satisfy its rules, and each overlaps")
    return (f"{path}: {those} {_or(blocking)}. Move or shorten what is in the way. A part that "
            f"{f.node.name or 'it'} may pass through must be named by an inside rule.")
