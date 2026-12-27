import re
from pathlib import Path

PATTERN_FILE = Path(__file__).with_name("redact.sed")
_COMMAND = re.compile(r"(?:/([^/]+)/(!?))?s/([^/]+)/([^/&]*)/(g?)")
_POSIX_SPACE = "[:space:]"


def _compile(pattern):
    return re.compile(pattern.replace(_POSIX_SPACE, r"\s"), re.ASCII)


def load_rules(path=PATTERN_FILE):
    rules = []
    for number, line in enumerate(path.read_text().splitlines(), 1):
        match = _COMMAND.fullmatch(line)
        if not match:
            raise ValueError(
                f"{path.name}:{number}: not a [/TEST/[!]]s/PATTERN/REPLACEMENT/[g] command"
            )
        test, negated, pattern, replacement, every = match.groups()
        rules.append(
            (_compile(test or ""), not negated, _compile(pattern), replacement, 0 if every else 1)
        )
    return tuple(rules)


_RULES = load_rules()


def redact_line(line):
    parts = line.split("\n")
    for test, wanted, pattern, replacement, count in _RULES:
        parts = [
            pattern.sub(replacement, part, count=count)
            if bool(test.search(part)) == wanted
            else part
            for part in parts
        ]
    return "\n".join(parts)
