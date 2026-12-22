"""Pure edits to user-owned settings and host instructions."""

import hashlib
import json
import re


class MergeError(ValueError):
    """Safe to display without disclosing any part of the input."""


def _text(data):
    try:
        return data.decode("utf-8")
    except UnicodeError:
        raise MergeError("expected UTF-8 text") from None


def _object(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise MergeError("duplicate JSON key")
    return result


def _invalid_number(_):
    raise MergeError("invalid JSON number")


# Keep numeric lexemes distinct from strings and avoid float rounding or
# Python's integer digit limit. We only serialize the small trusted example.
_DECODER = json.JSONDecoder(object_pairs_hook=_object, parse_constant=_invalid_number,
                            parse_int=str.encode, parse_float=str.encode)


def _check_strings(value):
    # The JSON decoder accepts escaped lone surrogates that cannot be UTF-8.
    if isinstance(value, str):
        value.encode()
    elif isinstance(value, dict):
        for key, item in value.items():
            key.encode()
            _check_strings(item)
    elif isinstance(value, list):
        for item in value:
            _check_strings(item)


def _settings(data):
    text = _text(data)
    try:
        root = _DECODER.decode(text)
        if "\\u" in text:
            _check_strings(root)
    except (json.JSONDecodeError, UnicodeError, RecursionError):
        raise MergeError("invalid settings JSON") from None
    if not isinstance(root, dict) or not isinstance(root.get("hooks", {}), dict):
        raise MergeError("expected settings and hooks objects")
    groups = root.get("hooks", {}).get("PreToolUse", [])
    if not isinstance(groups, list):
        raise MergeError("expected a PreToolUse array")
    for group in groups:
        if (not isinstance(group, dict) or not isinstance(group.get("matcher", ""), str)
                or not isinstance(group.get("hooks"), list)):
            raise MergeError("invalid PreToolUse group")
        for hook in group["hooks"]:
            if (not isinstance(hook, dict) or not isinstance(hook.get("type"), str)
                    or not hook["type"].strip()):
                raise MergeError("invalid PreToolUse hook")
            if hook["type"] == "command" and (
                    not isinstance(hook.get("command"), str) or not hook["command"].strip()):
                raise MergeError("invalid command hook")
    return text, groups


def _registration(data, seed):
    _, examples = _settings(seed)
    if len(examples) != 1 or len(examples[0]["hooks"]) != 1:
        raise MergeError("expected a single example hook")
    example = examples[0]
    target = example["hooks"][0]
    if (set(example) != {"matcher", "hooks"} or example["matcher"] not in ("Bash", "^Bash$")
            or target["type"] != "command" or set(target) - {"type", "command", "timeout"}):
        raise MergeError("invalid hook example")
    timeout = target.get("timeout")
    if "timeout" in target and (not isinstance(timeout, bytes) or not timeout.isdigit()):
        raise MergeError("invalid example timeout")

    text, groups = _settings(data)
    found = None
    for index, group in enumerate(groups):
        for hook in group["hooks"]:
            if hook.get("command") == target["command"]:
                if (found is not None or hook["type"] != "command"
                        or group.get("matcher") != example["matcher"]):
                    raise MergeError("conflicting or duplicate hook command")
                found = index
    return text, groups, example, found


def hook_present(data: bytes, seed: bytes) -> bool:
    _, _, _, found = _registration(data, seed)
    return found is not None


# Walk only the three validated containers on the target path. raw_decode
# handles nested objects and escaped keys without reformatting other settings.
_SPACE = re.compile(r"[ \t\r\n]*")


def _members(text, start):
    pos = _SPACE.match(text, start + 1).end()
    while text[pos] not in "]}":
        key = None
        if text[start] == "{":
            key, pos = _DECODER.raw_decode(text, pos)
            colon = _SPACE.match(text, pos).end()
            pos = _SPACE.match(text, colon + 1).end()
        _, end = _DECODER.raw_decode(text, pos)
        yield key, pos, end
        pos = _SPACE.match(text, end).end()
        if text[pos] == ",":
            pos = _SPACE.match(text, pos + 1).end()


def _container(text):
    start = _SPACE.match(text).end()
    for key in ("hooks", "PreToolUse"):
        items = list(_members(text, start))
        child = next((pos for name, pos, _ in items if name == key), None)
        if child is None:
            return start, items, key
        start = child
    return start, list(_members(text, start)), None


def merge_hook(data: bytes, seed: bytes) -> bytes:
    text, _, example, found = _registration(data, seed)
    if found is not None:
        return data
    start, items, missing = _container(text)
    try:
        addition = json.dumps(example, default=int)
    except ValueError:
        raise MergeError("invalid example timeout") from None
    if missing:
        addition = '"PreToolUse": [' + addition + ']'
        if missing == "hooks":
            addition = '"hooks": {' + addition + '}'
    pos = start + 1
    if items:
        addition = "," + _SPACE.match(text, pos).group() + addition
        pos = items[-1][2]
    return (text[:pos] + addition + text[pos:]).encode()


def remove_hook(data: bytes, seed: bytes) -> bytes:
    text, groups, example, found = _registration(data, seed)
    if found is None or groups[found] != example:
        raise MergeError("managed hook is missing or modified")
    _, items, _ = _container(text)
    _, start, end = items[found]
    if found:
        start = items[found - 1][2]
    elif len(items) > 1:
        end = items[1][1]
    # Empty containers may have belonged to the user before the merge.
    return (text[:start] + text[end:]).encode()


_MARKER = re.compile(rb"<!--\s*dotagents\s*:", re.I)
_BLOCK = re.compile(
    rb"^<!-- dotagents:begin v1 gap=([012]) sha256=([0-9a-f]{64}) -->(\r?\n)"
    rb"(.*?)^<!-- dotagents:end -->\3", re.M | re.S)


def _digest(gap, newline, body):
    # Keep added whitespace distinct from blank lines in the generated text.
    return hashlib.sha256(gap + b"\0" + newline + body).hexdigest().encode()


def _split(data):
    _text(data)
    if b"\0" in data:
        raise MergeError("invalid Markdown text")
    markers = _MARKER.findall(data)
    if not markers:
        return None
    match = _BLOCK.search(data) if len(markers) == 2 else None
    if not match:
        raise MergeError("ambiguous or damaged dotagents markers")
    count, digest, newline, body = match.groups()
    gap = newline * int(count)
    start = match.start() - len(gap)
    if (start < 0 or data[start:match.start()] != gap
            or _digest(gap, newline, body) != digest):
        raise MergeError("managed instructions were edited")
    return data[:start], gap, newline, data[match.end():]


def has_markdown(data: bytes) -> bool:
    return _split(data) is not None


def merge_markdown(data: bytes, generated: bytes) -> bytes:
    if _split(generated) is not None:
        raise MergeError("nested dotagents markers")
    parts = _split(data)
    if parts is None:
        before, after = data, b""
        ending = re.search(rb"\r?\n", data) or re.search(rb"\r?\n", generated)
        newline = ending.group() if ending else b"\n"
        gap = b"" if not data or data.endswith(newline * 2) else newline
        if data and not data.endswith(newline):
            gap += newline
    else:
        before, gap, newline, after = parts

    body = generated.replace(b"\r\n", b"\n").replace(b"\n", newline)
    if not body.endswith(newline):
        body += newline
    digest = _digest(gap, newline, body)
    header = b"<!-- dotagents:begin v1 gap=%d sha256=%s -->" % (gap.count(b"\n"), digest)
    return before + gap + header + newline + body + b"<!-- dotagents:end -->" + newline + after


def remove_markdown(data: bytes) -> bytes:
    parts = _split(data)
    if parts is None:
        raise MergeError("managed instructions are missing")
    before, _, _, after = parts
    return before + after
