"""`buildex check`: blocks of a capture that are not where or how the game would have them, and signs
that cannot be read. The rules read tags and shapes from the server's catalog, and nothing is
changed."""
import json
import unicodedata
from collections import Counter

from . import _core, _nbt, _update, directions
from ._loaded import SIDES, Loaded, beside, is_custom
from ._worktree import _count
from .blocks import Block, _namespaced
from .errors import BuildexError

AIR = {"air", "cave_air", "void_air"}
FLUID = {"water", "lava", "bubble_column"}
UNSEEN = {"light", "structure_void", "barrier"}
AROUND = ("north", "east", "south", "west")


def check(captures, only, limit):
    """Print what each rule finds in each capture; returns 1 when any found something."""
    names = [name.strip() for name in only.split(",")] if only is not None else list(RULES)
    unknown = [name for name in names if name not in RULES]
    if unknown:
        raise BuildexError(f"Unknown rule {', '.join(map(repr, unknown))}; rules: "
                           f"{' '.join(RULES)} (comma separated)")
    status = 0
    for capture in dict.fromkeys(captures):
        loaded = Loaded(capture)
        if len(captures) > 1:
            print(f"{capture}:")
        status |= _check(loaded, dict.fromkeys(names), limit)
    return status


def _check(loaded, names, limit):
    clean = []
    for name in names:
        found = RULES[name](loaded)
        if not found:
            clean.append(name)
            continue
        print(f"{name}  {len(found)}")
        places = {}
        for what, place in found:
            places.setdefault(what, []).append(place)
        for what, at in sorted(places.items(), key=lambda item: -len(item[1])):
            count = f"{len(at)} x " if len(at) > 1 else ""
            more = f", ... (--limit {len(at)})" if len(at) > limit else ""
            print(f"  {count}{what}:  {',  '.join(at[:limit])}{more}")
    if clean:
        print(f"nothing found: {' '.join(clean)}")
    return 0 if len(clean) == len(names) else 1


# Rules ---------------------------------------------------------------------------------------
# Each returns (what is wrong, where) pairs; those with the same text are printed together. A cell
# at the edge of the capture is given the benefit of the doubt: what is beside it is unknown.

def floating(loaded):
    """Groups of blocks joined face to face that touch neither the ground nor the capture's edge."""
    import numpy as np
    solid = loaded.where(lambda name, props, tags: name not in AIR | FLUID | UNSEEN)
    held = np.zeros_like(solid)
    for axis in range(3):
        for edge in (0, -1):
            face = [slice(None)] * 3
            face[axis] = edge
            held[tuple(face)] = solid[tuple(face)]
    count = -1
    while count != (count := int(held.sum())):
        for axis in range(3):
            h, s = np.moveaxis(held, axis, 0), np.moveaxis(solid, axis, 0)
            for i in range(1, len(h)):
                h[i] |= h[i - 1] & s[i]
            for i in range(len(h) - 2, -1, -1):
                h[i] |= h[i + 1] & s[i]
    left = set(map(tuple, np.argwhere(solid & ~held).tolist()))
    groups = []
    while left:
        group, todo = [], [left.pop()]
        while todo:
            cell = todo.pop()
            group.append(cell)
            for step in SIDES.values():
                near = tuple(a + b for a, b in zip(cell, step))
                if near in left:
                    left.remove(near)
                    todo.append(near)
        groups.append(group)
    lines = []
    for group in sorted(groups, key=len, reverse=True):
        low, high = (loaded.at([pick(cell[i] for cell in group) for i in range(3)])
                     for pick in (min, max))
        blocks = sorted(Counter(loaded.names[loaded.cells[cell]] for cell in group).items(),
                        key=lambda item: (-item[1], item[0]))[:3]
        where = _at(low) if low == high else f"{_at(low)} .. {_at(high)}"
        lines.append((f"{_count(len(group), 'block')} ("
                      + ", ".join(f"{name} {n}" for name, n in blocks) + ")", where))
    return lines


def leak(loaded):
    """Water and lava next to a place they would flow into."""
    lines = []
    wetted = FLUID | {"seagrass", "tall_seagrass", "kelp", "kelp_plant"}
    for fluid, reach in (("water", 7), ("lava", 6)):
        if fluid not in loaded.names:
            continue
        level = lambda props: int(props.get("level", 0))
        flows = loaded.where(lambda name, props, tags: name == fluid)
        source = loaded.where(lambda name, props, tags: name == fluid and level(props) == 0)
        spreads = loaded.where(lambda name, props, tags: name == fluid
                               and (level(props) < reach or level(props) >= 8))
        open_ = loaded.where(lambda name, props, tags: name not in wetted and not is_custom(name) and
                             (name in AIR or "washed_away_by_fluids" in tags))
        wet = loaded.where(lambda name, props, tags: name in wetted)
        down = beside(open_, "down", False)
        # A flow with room below goes down and not to the sides; a source does both.
        sideways = source | (spreads & ~down & ~beside(wet, "down", False))
        into = {"down": flows & down,
                **{side: sideways & beside(open_, side, False) for side in AROUND}}
        for cell in _cells(sum(into.values()) > 0):
            sides = " ".join(side for side, mask in into.items() if mask[cell])
            lines.append((f"{fluid} would flow {sides}", _at(loaded.at(cell))))
    return lines


def falling(loaded):
    """Sand, gravel, concrete powder and anvils with nothing below."""
    falls = loaded.where(lambda name, props, tags: not is_custom(name) and
                         bool(tags & {"sand", "concrete_powders", "anvil"})
                         or name in ("gravel", "suspicious_gravel", "dragon_egg"))
    return _lines(loaded, falls & beside(_yielding(loaded), "down", False), "would fall")


def unsupported(loaded):
    """Blocks that need another one beside them and do not have it: plants on the wrong ground,
    torches, carpets, rails, lanterns, ladders, signs and the like."""
    import numpy as np
    needs = [_need(name, props, tags) for name, props, tags
             in zip(loaded.names, loaded.props, loaded.tags)]
    holds = ~_yielding(loaded)
    found = []
    for need in dict.fromkeys(filter(None, needs)):
        side, ground, own = need
        those = np.array([each == need for each in needs])[loaded.cells]
        if ground is None:
            good, what = holds, "nothing"
        else:
            good = loaded.where(lambda name, props, tags: ground in tags or name in own)
            what = f"no {ground.removeprefix('supports_').replace('_', ' ')} ground"
        beyond = {"down": "below", "up": "above"}.get(side, f"to the {side}")
        bad = those & ~beside(good, side, True)
        found += [(cell, f"{what} {beyond}") for cell in _cells(bad)]
    vines = loaded.where(lambda name, props, tags: name == "vine")
    if vines.any():
        hangs = beside(vines, "up", True)
        for side in (*AROUND, "up"):
            hangs |= (loaded.where(lambda name, props, tags: name == "vine" and props[side] == "true")
                      & beside(holds, side, True))
        found += [(cell, "nothing to hang on") for cell in _cells(vines & ~hangs)]
    return [(f"{loaded.names[loaded.cells[cell]]}  {why}", _at(loaded.at(cell)))
            for cell, why in sorted(found)]


def half(loaded):
    """Doors, beds and tall plants without their other part."""
    lines = []
    for number, (name, props) in enumerate(zip(loaded.names, loaded.props)):
        if is_custom(name):
            continue
        if props.get("half") in ("lower", "upper"):
            other, missing = (("up", "upper half") if props["half"] == "lower"
                              else ("down", "lower half"))
            key, value = "half", "upper" if props["half"] == "lower" else "lower"
        elif props.get("part") in ("head", "foot") and "facing" in props:
            other, missing = ((props["facing"], "head") if props["part"] == "foot"
                              else (directions.opposite(props["facing"]), "foot"))
            key, value = "part", "head" if props["part"] == "foot" else "foot"
        else:
            continue
        fits = loaded.where(lambda n, p, tags: n == name and p.get(key) == value
                            and p.get("facing") == props.get("facing"))
        lines += _lines(loaded, (loaded.cells == number) & ~beside(fits, other, True),
                        f"without its {missing}")
    return lines


def unconnected(loaded):
    """Fences, panes, bars, walls, gates and stairs whose state is not the one the game would give
    them beside their neighbors."""
    import numpy as np
    families = _update.update.DEFAULT
    _core.catalog.update(blocks={entry["id"]: entry for entry in loaded.catalog["blocks"]},
                         present=True)
    _update.reset()
    _core._reads.clear()
    try:
        kinds = np.array([_update._family(_namespaced(name)) in families for name in loaded.names])
        lines = []
        for cell in _cells(kinds[loaded.cells]):
            if any(n in (0, size - 1) for n, size in zip(cell, loaded.cells.shape)):
                continue
            for step in ((0, 0, 0), *SIDES.values()):
                near = tuple(a + b for a, b in zip(cell, step))
                if near not in _core._reads:
                    _core._reads[near] = (loaded.looks[loaded.cells[near]], None)
            block = Block.parse(loaded.states[loaded.cells[cell]], validate=False)
            fitting = _update._own(_update._family(block.id), block, cell)
            if str(fitting) != str(block):
                now, then = block.props, fitting.props
                what = (f"shape={now['shape']}, the game would make it {then['shape']}"
                        if "shape" in now else "not joined to its neighbors as the game would")
                lines.append((f"{block.name}  {what}", _at(loaded.at(cell))))
        return lines
    finally:
        _core._reads.clear()
        _core.finish()


def sign(loaded):
    """Signs without text on a side that shows, and lines wider than the sign. The game wraps such
    a line and draws only the first part."""
    lines = []
    for cell, data in sorted(loaded.data.items()):
        name = loaded.names[loaded.cells[cell]]
        if is_custom(name) or not name.endswith("_sign"):
            continue
        text = _sign_text(data)
        if text is None:
            continue
        # Only a wall sign has its back to a wall: one that hangs from a wall sticks out of it.
        shows = ("front",) if name.endswith("_wall_sign") else ("front", "back")
        blank = [side for side, rows in text.items() if all(map(_is_blank, rows))]
        found = (["empty"] if len(blank) == 2 else
                 [f"empty on the {side}" for side in blank if side in shows])
        widest = 60 if name.endswith("_hanging_sign") else 90
        for side in shows:
            for number, row in enumerate(text[side], 1):
                over = _width(row) - widest
                if over > 0:
                    said = json.dumps("".join(letter or "..." for letter, _ in row),
                                      ensure_ascii=False)
                    least = "at least " if any(letter is None for letter, _ in row) else ""
                    found.append(f"{said} on line {number} of the {side} is {least}"
                                 f"{_count(over if over % 1 else int(over), 'pixel')} too wide")
        lines += [(f"{name}  {what}", _at(loaded.at(cell))) for what in found]
    return lines


RULES = {rule.__name__: rule
         for rule in (floating, leak, falling, unsupported, half, unconnected, sign)}


# What a block stands on or hangs from ----------------------------------------------------------

_CROPS = {"wheat", "carrots", "potatoes", "beetroots", "torchflower_crop", "pitcher_crop"}
_DRY = {"dead_bush", "short_dry_grass", "tall_dry_grass"}
_PLANTS = {"short_grass", "fern", "bush", "firefly_bush", "tall_grass", "large_fern", "sunflower",
           "lilac", "rose_bush", "peony", "pitcher_plant", "sweet_berry_bush", "pink_petals",
           "wildflowers"}
# Blocks whose ground has a tag of their own, supports_<name>; some also stand on themselves.
_OWN_GROUND = {"melon_stem", "pumpkin_stem", "nether_wart", "sugar_cane", "cactus", "bamboo",
               "azalea", "crimson_fungus", "crimson_roots", "warped_fungus", "warped_roots",
               "nether_sprouts", "wither_rose", "small_dripleaf"}
_ON_TOP = {"torch", "soul_torch", "redstone_torch", "copper_torch", "redstone_wire", "repeater",
           "comparator", "snow", "cake", "leaf_litter", "brown_mushroom", "red_mushroom",
           "moss_carpet", "pale_moss_carpet"}
_BELOW = {"hanging_roots", "spore_blossom"}


def _need(name, props, tags):
    """(side, tag of the blocks that will do or None for any, names that will do too), or None."""
    if is_custom(name) or props.get("half") == "upper":
        return None         # the half rule looks after an upper half
    ground = ("supports_crops" if name in _CROPS else
              "supports_dry_vegetation" if name in _DRY else
              "supports_azalea" if name == "flowering_azalea" else
              "supports_" + name if name in _OWN_GROUND else
              "supports_mangrove_propagule" if name == "mangrove_propagule" else
              "supports_vegetation" if name in _PLANTS or tags & {"small_flowers", "saplings"}
              else None)
    if ground is not None and props.get("hanging") != "true":
        own = (name, "bamboo_sapling") if name in ("sugar_cane", "cactus", "bamboo") else ()
        return "down", ground, own
    if "lanterns" in tags or name == "lantern":
        return ("up" if props.get("hanging") == "true" else "down"), None, ()
    if name in _BELOW or "ceiling_hanging_signs" in tags:
        return "up", None, ()
    if (name in _ON_TOP or tags & {"wool_carpets", "rails", "pressure_plates", "candles",
                                   "candle_cakes", "standing_signs", "doors"}
            or name.endswith("_banner") and "rotation" in props):
        return "down", None, ()
    if "buttons" in tags or name == "lever":
        side = {"floor": "down", "ceiling": "up"}.get(props["face"])
        return side or directions.opposite(props["facing"]), None, ()
    if (name.endswith(("wall_torch", "_wall_banner")) or "wall_signs" in tags
            or name in ("ladder", "tripwire_hook")):
        return directions.opposite(props["facing"]), None, ()
    if name == "cocoa":
        return props["facing"], "supports_cocoa", ()
    return None


def _yielding(loaded):
    """Cells that hold nothing up: air, fluids and what a placed block would replace."""
    return loaded.where(lambda name, props, tags: name in AIR | FLUID
                        or "replaceable" in tags and not (name == "snow" and props["layers"] == "8"))


def _cells(mask):
    import numpy as np
    return map(tuple, np.argwhere(mask).tolist())


def _lines(loaded, mask, why):
    return [(f"{loaded.names[loaded.cells[cell]]}  {why}", _at(loaded.at(cell)))
            for cell in _cells(mask)]


def _at(position):
    return " ".join(map(str, position))


# What signs say --------------------------------------------------------------------------------
# A line is a list of (letter, whether it is bold). The letter is None for a part that only the game
# can write out, such as a translation, or that is in another font.

def _sign_text(data):
    """{"front": lines, "back": lines} of a sign's block-entity data, or None when it has no text
    to read."""
    try:
        tag = _nbt.parse_snbt(data.get("clientSnbt", "{}"))
    except _nbt.NBTError:
        tag = {}
    if "front_text" in tag or "back_text" in tag:
        # As the game has it; the written fields hold it without its styles.
        return {side: [list(_letters(line)) for line in tag.get(f"{side}_text", {}).get("messages", ())]
                for side in ("front", "back")}
    if "front" in data and "back" in data:
        return {side: [list(_letters(line)) for line in data[side]["lines"]]
                for side in ("front", "back")}
    return None


def _letters(part, bold=False, font="minecraft:default"):
    """The letters of a text component."""
    if isinstance(part, list):
        # The others are written in the style of the first.
        if part and isinstance(part[0], dict):
            bold, font = bool(part[0].get("bold", bold)), part[0].get("font", font)
        for each in part:
            yield from _letters(each, bold, font)
        return
    if isinstance(part, dict) and set(part) == {""}:
        part = part[""]         # how a list of mixed tags holds a string
    if isinstance(part, str):
        part = {"text": part}
    bold, font = bool(part.get("bold", bold)), part.get("font", font)
    text = part.get("text")
    if text is None or text and font not in ("minecraft:default", "default"):
        yield None, bold
    else:
        now, letters = bold, iter(text)
        for letter in letters:
            if letter != "\u00a7":
                yield letter, now
                continue
            code = next(letters, "").lower()
            now = True if code == "l" else bold if code == "r" else (
                now and code not in set("0123456789abcdef"))
    for each in part.get("extra", ()):
        yield from _letters(each, bold, font)


def _is_blank(row):
    return all(letter is not None and letter.isspace() for letter, _ in row)


def _width(row):
    """The pixels that the known letters of a line take, without the spaces at its end."""
    end = len(row)
    while end and row[end - 1][0] == " ":
        end -= 1
    return sum(_advance(letter, bold) for letter, bold in row[:end] if letter is not None)


def _advance(letter, bold):
    """The pixels from a letter to the next one in the game's default font."""
    if letter not in _ADVANCES and unicodedata.east_asian_width(letter) in "WF":
        # From Unifont, at half its size, where bold is half a pixel wider too.
        return (8 if "\uac00" <= letter <= "\ud7a3" else 9) + bold / 2
    return _ADVANCES.get(letter, 6) + bold


# Measured from the font's pictures in Minecraft 26.4.1: the Latin, Greek and Cyrillic letters, marks
# and symbols that are not 6 wide, and the emoji that it draws itself.
_ADVANCES = {letter: advance for advance, letters in {
    2: "!',.:;i|¡¦·ıǀǃ;·і⁏⏽",
    3: "`l´ìíįĺļίι‘’‚•′‵",
    4: " \"()*I[]t{}¨­¹ÌÍÎÏîïĪīĮİľŀţŧſƖƗƚƫƭǁǏǐțȴΙΪϊІЇїӀ‐‑‹›‼⁎⁑⁒∥⋆⏴⏵⏸◘◦♀♩♭♮",
    5: "<>fkª°²³ºĨĩĬĭĳķĸłťƙǩȊȋȶκгкѓќҕӄӷ“”„″‶⁊∁⌡▌●",
    6: "⚡〒ㄥ＋",
    7: "@~«¶»ÐĐđħŁƀƄƅƇƈƉƑƓƝƬƳǤǥȽɃɇɈɉɊɋɌɍσϔЊЋДЦЪдщъыђњћѢѣѴѵѶѷҊҋҌҍҒҗҚҞҠҢңҤҥҨҩҲҳҵҶҷӅӆӉӊӍӎӹӺԆԇԎԏ"
       "ԤԥԦԧԨԩԬԭԮԯ–‴‷⁋₣₫€₭₺₽₾⅟⇵√∝≈≡≢⏩⏪⏯▶▷◀◁⛄✔✘❌🔥🪓",
    8: "¤©®¼½¾ďĦŉƁƊƠơƢƣƤƯưƴǉȡȵɄɎɏΆΈΉΌΎΏωώЂЉЖФШЫЮюљҴҼҽҾҿӁӜӸԄԅ…‰※⁂⁈⁉₦₩₪₱₳₴₷₻℗⅙⅚←→⇄∀∅∛∜∞≔⌀⌂⌘⌚⌛⌠"
       "⏭⏮⏳⏻⏼║╖╗╜╝╢╣░◎☂☃☄★☆☈☔☠☻♫♬⚀⚁⚂⚃⚄⚅⚐⚑⚓⚔⚗⛨✂✉✎❄❤⭐🔔🧪🪣",
    9: "ƕǶЩҖҦҧԂԃԈԉԊԋԔԕԖԗԠԡԢԣ—‱⁗™⅐⅑⅓⅔⅕⅖⅗⅛⅜⅝⅞↉↔⇏⇒⇔─┌└├┬┴┼═╒╓╔╘╙╚╞╟╠╤╥╦╧╨╩╪╫╬▀▄█▐▒▓☀☁☽⛈⛏",
    10: "ÆæŒœǄǅǆǇǈǊǋǌǢǣǱǲǳǼǽȸȹϓӔӕԘԙԪԫ⁇₧₨₯№ℹ⅒⅘①②③④⑤⑥⑦⑧⑨⑩⑪⑫⑬⑭⑮⑯⑰⑱⑲⑳ⒶⒷⒸⒹⒺⒻⒼⒽⒾⒿⓀⓁⓂⓃⓄⓅⓆⓇⓈⓉⓊⓋⓌⓍⓎⓏⓐⓑ"
        "ⓒⓓⓔⓕⓖⓗⓘⓙⓚⓛⓜⓝⓞⓟⓠⓡⓢⓣⓤⓥⓦⓧⓨⓩ⓪☐☑☒☜☞☮☯⚠",
}.items() for letter in letters}
