"""Binary NBT (big-endian, as in Minecraft and WorldEdit files) and SNBT text.

Values are Python objects; the integer, float and array types below keep their tag type so a
document writes back as it was read. `str` is a string tag, `dict` a compound, `List` a list."""
import re
import struct


class Byte(int):
    tag = 1


class Short(int):
    tag = 2


class Int(int):
    tag = 3


class Long(int):
    tag = 4


class Float(float):
    tag = 5


class Double(float):
    tag = 6


class ByteArray(bytes):
    tag = 7


class List(list):
    tag = 9


class IntArray(list):
    tag = 11


class LongArray(list):
    tag = 12


MAX_DEPTH = 512


class NBTError(ValueError):
    """Malformed NBT or SNBT."""


def _tag(value):
    if isinstance(value, bool):
        return Byte.tag
    if hasattr(value, "tag"):
        return value.tag
    if isinstance(value, str):
        return 8
    if isinstance(value, dict):
        return 10
    if isinstance(value, int):
        return Int.tag
    if isinstance(value, float):
        return Double.tag
    if isinstance(value, (bytes, bytearray)):
        return ByteArray.tag
    if isinstance(value, list):
        return List.tag
    raise NBTError(f"No NBT tag for {type(value).__name__}")


# Binary ------------------------------------------------------------------------------------

def read(data):
    """(root name, root compound) of an uncompressed NBT document."""
    reader = _Reader(data)
    if reader.unpack(">b") != 10:
        raise NBTError("the root tag is not a compound")
    name = reader.string()
    return name, reader.value(10, 0)


class _Reader:
    def __init__(self, data):
        self.data = memoryview(data)
        self.at = 0

    def take(self, count):
        if count < 0 or self.at + count > len(self.data):
            raise NBTError(f"data ends at byte {len(self.data)}, needed {count} more after {self.at}")
        chunk = self.data[self.at:self.at + count]
        self.at += count
        return chunk

    def unpack(self, form):
        return struct.unpack(form, self.take(struct.calcsize(form)))[0]

    def string(self):
        return bytes(self.take(self.unpack(">H"))).decode("utf-8", "replace")

    def count(self, size):
        count = self.unpack(">i")
        if count < 0 or count * size > len(self.data) - self.at:
            raise NBTError(f"an array or list claims {count} entries, more than the data holds")
        return count

    def value(self, tag, depth):
        if depth > MAX_DEPTH:
            raise NBTError("nesting is too deep")
        if tag == 1:
            return Byte(self.unpack(">b"))
        if tag == 2:
            return Short(self.unpack(">h"))
        if tag == 3:
            return Int(self.unpack(">i"))
        if tag == 4:
            return Long(self.unpack(">q"))
        if tag == 5:
            return Float(self.unpack(">f"))
        if tag == 6:
            return Double(self.unpack(">d"))
        if tag == 7:
            return ByteArray(self.take(self.count(1)))
        if tag == 8:
            return self.string()
        if tag == 9:
            element = self.unpack(">b")
            count = self.count(1 if element else 0)
            return List(self.value(element, depth + 1) for _ in range(count))
        if tag == 10:
            fields = {}
            while (child := self.unpack(">b")) != 0:
                name = self.string()
                fields[name] = self.value(child, depth + 1)
            return fields
        if tag == 11:
            count = self.count(4)
            return IntArray(struct.unpack(f">{count}i", self.take(4 * count)))
        if tag == 12:
            count = self.count(8)
            return LongArray(struct.unpack(f">{count}q", self.take(8 * count)))
        raise NBTError(f"unknown tag type {tag}")


def write(name, root):
    """An uncompressed NBT document with a named root compound."""
    out = bytearray(b"\x0a")
    _string(out, name)
    _value(out, root, 10)
    return bytes(out)


def _string(out, text):
    raw = text.encode("utf-8")
    if len(raw) > 65535:
        raise NBTError("a string is longer than 65,535 bytes")
    out += struct.pack(">H", len(raw)) + raw


def _value(out, value, tag):
    if tag == 1:
        out += struct.pack(">b", int(value))
    elif tag == 2:
        out += struct.pack(">h", value)
    elif tag == 3:
        out += struct.pack(">i", value)
    elif tag == 4:
        out += struct.pack(">q", value)
    elif tag == 5:
        out += struct.pack(">f", value)
    elif tag == 6:
        out += struct.pack(">d", value)
    elif tag == 7:
        out += struct.pack(">i", len(value)) + bytes(value)
    elif tag == 8:
        _string(out, value)
    elif tag == 9:
        element = _tag(value[0]) if value else 0
        if any(_tag(item) != element for item in value):
            raise NBTError("a list mixes tag types")
        out += struct.pack(">bi", element, len(value))
        for item in value:
            _value(out, item, element)
    elif tag == 10:
        for key, child in value.items():
            child_tag = _tag(child)
            out += struct.pack(">b", child_tag)
            _string(out, key)
            _value(out, child, child_tag)
        out += b"\x00"
    elif tag == 11:
        out += struct.pack(f">i{len(value)}i", len(value), *value)
    elif tag == 12:
        out += struct.pack(f">i{len(value)}q", len(value), *value)


# SNBT --------------------------------------------------------------------------------------

_NUMBER = re.compile(r"[-+]?(?:[0-9][0-9_]*\.?[0-9_]*|\.[0-9][0-9_]*)(?:[eE][-+]?[0-9_]+)?"
                     r"(?:[us]?[bslBSL]|[fdFD])?")
_BARE = re.compile(r"[A-Za-z0-9._+\-]+")
_ESCAPES = {"\\": "\\", "'": "'", '"': '"', "n": "\n", "t": "\t", "r": "\r", "b": "\b",
            "f": "\f", "s": " "}
_INTEGER = {"b": Byte, "s": Short, "l": Long, "": Int}


def parse_snbt(text):
    """The value of an SNBT text such as `{patterns:[{color:"red",pattern:"minecraft:stripe"}]}`."""
    parser = _Snbt(text)
    value = parser.value(0)
    parser.space()
    if parser.at != len(text):
        raise NBTError(f"unexpected text at {parser.at}: {text[parser.at:parser.at + 20]!r}")
    return value


class _Snbt:
    def __init__(self, text):
        self.text = text
        self.at = 0

    def space(self):
        while self.at < len(self.text) and self.text[self.at].isspace():
            self.at += 1

    def peek(self):
        self.space()
        return self.text[self.at] if self.at < len(self.text) else ""

    def expect(self, char):
        if self.peek() != char:
            raise NBTError(f"expected {char!r} at {self.at}")
        self.at += 1

    def value(self, depth):
        if depth > MAX_DEPTH:
            raise NBTError("nesting is too deep")
        char = self.peek()
        if char == "{":
            return self.compound(depth)
        if char == "[":
            return self.list(depth)
        if char in "\"'":
            return self.quoted()
        return self.scalar()

    def compound(self, depth):
        self.expect("{")
        fields = {}
        if self.peek() == "}":
            self.at += 1
            return fields
        while True:
            key = self.quoted() if self.peek() in "\"'" else self.bare()
            self.expect(":")
            fields[key] = self.value(depth + 1)
            if self.peek() == ",":
                self.at += 1
                if self.peek() == "}":
                    self.at += 1
                    return fields
                continue
            self.expect("}")
            return fields

    def list(self, depth):
        self.expect("[")
        kind = self.text[self.at:self.at + 2]
        if kind[:1] in ("B", "I", "L") and kind[1:2] == ";":
            self.at += 2
            items = self.items(depth)
            if kind[0] == "B":
                return ByteArray(bytes(int(v) & 0xFF for v in items))
            return (IntArray if kind[0] == "I" else LongArray)(int(v) for v in items)
        return List(self.items(depth))

    def items(self, depth):
        items = []
        if self.peek() == "]":
            self.at += 1
            return items
        while True:
            items.append(self.value(depth + 1))
            if self.peek() == ",":
                self.at += 1
                if self.peek() == "]":
                    self.at += 1
                    return items
                continue
            self.expect("]")
            return items

    def quoted(self):
        quote = self.text[self.at]
        self.at += 1
        out = []
        while True:
            if self.at >= len(self.text):
                raise NBTError("a quoted string is not closed")
            char = self.text[self.at]
            self.at += 1
            if char == quote:
                return "".join(out)
            if char != "\\":
                out.append(char)
                continue
            code = self.text[self.at:self.at + 1]
            self.at += 1
            if code in _ESCAPES:
                out.append(_ESCAPES[code])
            elif code in ("x", "u", "U"):
                size = {"x": 2, "u": 4, "U": 8}[code]
                digits = self.text[self.at:self.at + size]
                self.at += size
                try:
                    out.append(chr(int(digits, 16)))
                except ValueError:
                    raise NBTError(f"bad escape \\{code}{digits}") from None
            else:
                raise NBTError(f"unknown escape \\{code}")

    def bare(self):
        self.space()
        match = _BARE.match(self.text, self.at)
        if not match:
            raise NBTError(f"expected a name or value at {self.at}")
        self.at = match.end()
        return match.group()

    def scalar(self):
        word = self.bare()
        if word in ("true", "false"):
            return Byte(word == "true")
        number = _number(word)
        return word if number is None else number


def _number(word):
    """The typed number a bare SNBT word stands for, or None when it is a plain string."""
    if not _NUMBER.fullmatch(word):
        return None
    body = word.replace("_", "")
    last = body[-1].lower()
    if last in "fd":
        return (Float if last == "f" else Double)(float(body[:-1]))
    suffix = ""
    if last in "bsl":
        suffix = last
        body = body[:-1]
        if body[-1:].lower() in ("u", "s"):
            body = body[:-1]
    if "." in body or "e" in body.lower():
        return None if suffix else Double(float(body))
    return _INTEGER[suffix](int(body))
