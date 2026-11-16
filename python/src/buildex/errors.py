"""Error types raised by the buildex API. Messages name the offending value and the valid choices."""


class BuildexError(Exception):
    """Base class for every buildex error."""


class BlockError(BuildexError, ValueError):
    """Unknown block id, property, value, banner pattern or dye color."""


class RegionError(BuildexError):
    """A placement fell outside an active region, or a named region is unknown."""


class MaskError(BuildexError):
    """A placement was rejected by an active mask with violation='error'."""


class LimitError(BuildexError):
    """A run limit (reads or placements) was exceeded."""


class FileError(BuildexError, ValueError):
    """Invalid file path or file contents."""


class PluginError(BuildexError):
    """The plugin answered a request with an error. `code` is the plugin's snake_case error code
    for branching on; `message` is its sentence for showing."""

    def __init__(self, code, message):
        super().__init__(f"{message} ({code})")
        self.code = code
        self.message = message
