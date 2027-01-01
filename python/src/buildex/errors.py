"""Error types raised by the buildex API. Messages name the offending value and the valid choices."""


class BuildexError(Exception):
    """Base class for every buildex error."""


class BlockError(BuildexError, ValueError):
    """Unknown block id, property, value, banner pattern or dye color."""


class RegionError(BuildexError):
    """A placement fell outside an active region, a named region is unknown, or a region cannot
    be saved under its name, tags or color."""


class MaskError(BuildexError):
    """A placement was rejected by an active mask with violation='error'."""


class LimitError(BuildexError):
    """A run limit (reads or placements) was exceeded."""


class FileError(BuildexError, ValueError):
    """Invalid file path or file contents."""


class PluginError(BuildexError):
    """The plugin answered a request with an error. `code` is the plugin's snake_case error code
    for branching on; `message` is its sentence for showing; `error` is the whole error object,
    including fields some errors add (for example `total`, `box` and `items` of `conflicts`)."""

    def __init__(self, code, message, error=None):
        super().__init__(f"{message} ({code})")
        self.code = code
        self.message = message
        self.error = dict(error) if error else {"code": code, "message": message}


class LayoutError(BuildexError, ValueError):
    """A layout plan cannot be solved exactly. `problems` is the list of messages, one per
    problem; the exception text is the list joined by newlines. `plans` iterates over every plan
    when solve(unique=True) found more than one, and is empty otherwise."""

    def __init__(self, problems, plans=()):
        self.problems = [problems] if isinstance(problems, str) else list(problems)
        self.plans = plans
        super().__init__("\n".join(self.problems))
