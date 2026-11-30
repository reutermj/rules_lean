"""A reader for the subset of TOML used by Lake's `lakefile.toml`.

Supports comments, `[table]` and `[[array.of.tables]]` headers, bare, quoted and dotted keys
(dotted keys stay flat, e.g. `linter.missingDocs`, which is how Lake treats option names), basic
strings, booleans, integers, arrays and inline tables. Anything else fails loudly rather than
being misread.
"""

def _fail(msg, line):
    fail("lakefile.toml: %s in line: %s" % (msg, line))

def _skip_space(s, i):
    for _ in range(len(s) + 1):
        if i < len(s) and s[i] in " \t":
            i += 1
        else:
            break
    return i

def _parse_key(s, i, line):
    i = _skip_space(s, i)
    if i < len(s) and s[i] == '"':
        end = s.find('"', i + 1)
        if end < 0:
            _fail("unterminated key", line)
        key = s[i + 1:end]
        i = end + 1
    else:
        start = i
        for _ in range(len(s) + 1):
            if i < len(s) and (s[i].isalnum() or s[i] in "_-."):
                i += 1
            else:
                break
        key = s[start:i]
    if not key:
        _fail("expected a key", line)
    return key, _skip_space(s, i)

def _parse_string(s, i, line):
    # s[i] == '"'. Handles the escapes `\\` and `\"`.
    out = []
    i += 1
    for _ in range(len(s) + 1):
        if i >= len(s):
            _fail("unterminated string", line)
        c = s[i]
        if c == "\\":
            if i + 1 >= len(s) or s[i + 1] not in "\\\"":
                _fail("unsupported escape", line)
            out.append(s[i + 1])
            i += 2
        elif c == '"':
            return "".join(out), i + 1
        else:
            out.append(c)
            i += 1
    _fail("unterminated string", line)
    return None

def _parse_scalar(s, i, line):
    start = i
    for _ in range(len(s) + 1):
        if i < len(s) and s[i] not in ",]} \t":
            i += 1
        else:
            break
    word = s[start:i]
    if word == "true":
        return True, i
    if word == "false":
        return False, i
    if word.lstrip("-").isdigit():
        return int(word), i
    _fail("unsupported value %r" % word, line)
    return None

def _parse_atom(s, i, line):
    # A string or scalar starting at s[i].
    if s[i] == '"':
        return _parse_string(s, i, line)
    return _parse_scalar(s, i, line)

def _parse_value(s, i, line):
    """Parses one value starting at s[i]. Nested arrays and inline tables use a work stack."""
    i = _skip_space(s, i)
    if i >= len(s):
        _fail("expected a value", line)
    if s[i] not in "[{":
        return _parse_atom(s, i, line)

    # Containers: a stack of (container, pending key for tables) frames.
    root = [] if s[i] == "[" else {}
    stack = [(root, None)]
    i += 1
    for _ in range(len(s) + 1):
        i = _skip_space(s, i)
        if i >= len(s):
            _fail("unterminated array or table", line)
        container, _ = stack[-1]
        c = s[i]
        if c == ",":
            i += 1
            continue
        if c in "]}":
            stack.pop()
            i += 1
            if not stack:
                return root, i
            continue
        if type(container) == "dict":
            key, i = _parse_key(s, i, line)
            if i >= len(s) or s[i] != "=":
                _fail("expected `=` in inline table", line)
            i = _skip_space(s, i + 1)
        else:
            key = None
        opened = s[i] in "[{"
        if opened:
            child = [] if s[i] == "[" else {}
            i += 1
        else:
            child, i = _parse_atom(s, i, line)
        if key == None:
            container.append(child)
        else:
            container[key] = child
        if opened:
            stack.append((child, None))
    _fail("value too deeply nested", line)
    return None

def _strip_comment(line):
    in_string = False
    for i in range(len(line)):
        c = line[i]
        if c == '"' and (i == 0 or line[i - 1] != "\\"):
            in_string = not in_string
        elif c == "#" and not in_string:
            return line[:i]
    return line

def parse_toml(text):
    """Parses `text` into a dict; `[[x]]` tables become lists of dicts under `x`."""
    doc = {}
    current = doc
    for raw in text.splitlines():
        line = _strip_comment(raw).strip()
        if not line:
            continue
        if line.startswith("[["):
            if not line.endswith("]]"):
                _fail("malformed table header", raw)
            name = line[2:-2].strip()
            current = {}
            doc.setdefault(name, []).append(current)
        elif line.startswith("["):
            if not line.endswith("]"):
                _fail("malformed table header", raw)
            name = line[1:-1].strip()
            current = doc.setdefault(name, {})
        else:
            key, i = _parse_key(line, 0, raw)
            if i >= len(line) or line[i] != "=":
                _fail("expected `=`", raw)
            value, i = _parse_value(line, i + 1, raw)
            if _skip_space(line, i) != len(line):
                _fail("unexpected text after value (multi-line values are not supported)", raw)
            current[key] = value
    return doc
