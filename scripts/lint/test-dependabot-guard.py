import importlib.util
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location(
    "dependabot_coverage", ROOT / "scripts/lint/test-dependabot-coverage.py"
)
coverage = importlib.util.module_from_spec(spec)
spec.loader.exec_module(coverage)

orig = (ROOT / ".github/dependabot.yml").read_text()
R = '    ignore:\n      - dependency-name: "rust"\n\n'
T = '        patterns: ["*"]\n\n  - package-ecosystem: "docker"\n    directory: "/tests/integration/mergemine"'
TT = '        patterns: ["*"]\n{}\n  - package-ecosystem: "docker"\n    directory: "/tests/integration/mergemine"'
M = '      - dependency-name: "pithead-dashboard"\n'
H = '      - "/tests/runner"\n      - "/.config/hadolint"'
cases = [
    (
        "mergemine: unquoted debian",
        R,
        '    ignore:\n      - dependency-name: "rust"\n      - dependency-name: debian\n\n',
        1,
    ),
    (
        "mergemine: single-quoted debian",
        R,
        "    ignore:\n      - dependency-name: \"rust\"\n      - dependency-name: 'debian'\n\n",
        1,
    ),
    (
        "mergemine: quoted debian",
        R,
        '    ignore:\n      - dependency-name: "rust"\n      - dependency-name: "debian"\n\n',
        1,
    ),
    ("mergemine: ignore: # comment, *", R, '    ignore: # x\n      - dependency-name: "*"\n\n', 1),
    ("mergemine: flow-style *", R, '    ignore: [{dependency-name: "*"}]\n\n', 1),
    ("mergemine: explicit key ? ignore", R, '    ? ignore\n    : - dependency-name: "*"\n\n', 1),
    ("mergemine: tagged !!str ignore", R, '    !!str ignore:\n      - dependency-name: "*"\n\n', 1),
    ("mergemine: anchored key", R, '    &ig ignore:\n      - dependency-name: "*"\n\n', 1),
    ("mergemine: escaped key", R, '    "ign\\x6fre":\n      - dependency-name: "*"\n\n', 1),
    (
        "mergemine: comment decoy + escaped name",
        R,
        '    ignore:\n      # dependency-name: rust\n      - "dependency\\x2dname": "*"\n\n',
        1,
    ),
    (
        "mergemine: value on next line",
        R,
        '    ignore:\n      - dependency-name:\n          "*"\n\n',
        1,
    ),
    (
        "mergemine: rust with update-types",
        R,
        '    ignore:\n      - dependency-name: "rust"\n        update-types: ["version-update:semver-patch"]\n\n',
        1,
    ),
    (
        "mergemine: rust with versions",
        R,
        '    ignore:\n      - dependency-name: "rust"\n        versions: [">=1.91"]\n\n',
        1,
    ),
    (
        "mergemine: allow no-such-image",
        R,
        R[:-1] + '    allow:\n      - dependency-name: "no-such-image"\n\n',
        1,
    ),
    (
        "mergemine: exclude-paths",
        R,
        R[:-1] + '    exclude-paths: ["tests/integration/mergemine/Dockerfile"]\n\n',
        1,
    ),
    ("mergemine: open-pull-requests-limit 0", R, R[:-1] + "    open-pull-requests-limit: 0\n\n", 1),
    (
        "mergemine: duplicate ignore key",
        R,
        '    ignore:\n      - dependency-name: "*"\n    ignore:\n      - dependency-name: "rust"\n\n',
        1,
    ),
    (
        "mergemine: in both entries",
        H,
        '      - "/tests/runner"\n      - "/tests/integration/mergemine"\n      - "/.config/hadolint"',
        1,
    ),
    (
        "mergemine: extra glob entry ignoring *",
        T,
        TT.format(
            '\n  - package-ecosystem: "docker"\n    directories: ["/tests/integration/merge*"]\n    schedule:\n      interval: "weekly"\n    ignore:\n      - dependency-name: "*"\n'
        ),
        1,
    ),
    (
        "mergemine: unquoted rust only (allowed)",
        R,
        "    ignore:\n      - dependency-name: rust\n\n",
        0,
    ),
    ("mergemine: no ignore (allowed)", R, "\n", 0),
    ("runner: tagged ignore", T, TT.format('    !!str ignore:\n      - dependency-name: "*"\n'), 1),
    (
        "runner: explicit-key ignore",
        T,
        TT.format('    ? ignore\n    : - dependency-name: "*"\n'),
        1,
    ),
    ("runner: allow", T, TT.format('    allow:\n      - dependency-name: "no-such-image"\n'), 1),
    (
        "runner: trailing-slash entry ignoring *",
        T,
        TT.format(
            '\n  - package-ecosystem: "docker"\n    directory: "/tests/runner/"\n    schedule:\n      interval: "weekly"\n    ignore:\n      - dependency-name: "*"\n'
        ),
        1,
    ),
    ("mini-stack: next-line *", M, M + '      - dependency-name:\n          "*"\n', 1),
    ("mini-stack: explicit-key *", M, M + '      - ? dependency-name\n        : "*"\n', 1),
    ("mini-stack: comma value", M, '      - dependency-name: "pithead-dashboard,*"\n', 1),
    ("mini-stack: space-star", M, '      - dependency-name: " *"\n', 1),
    ("mini-stack: unquoted other", M, "      - dependency-name: monerod\n", 1),
    ("mini-stack: list name", M, '      - dependency-name: ["a", "b"]\n', 1),
    ("mini-stack: allow", M, M + '    allow:\n      - dependency-name: "no-such-image"\n', 1),
    ("file: scalar update item", "updates:\n", "updates:\n  - just-a-string\n", 1),
    (
        "mergemine: merge key injects ignore *",
        R,
        R[:-1] + '    <<: {ignore: [{dependency-name: "*"}]}\n\n',
        1,
    ),
    ("mergemine: cooldown", R, R[:-1] + "    cooldown:\n      semver-major-days: 3650\n\n", 1),
    ("mergemine: target-branch", R, R[:-1] + '    target-branch: "no-such-branch"\n\n', 1),
    (
        "mergemine: second entry via ./ path",
        T,
        TT.format(
            '\n  - package-ecosystem: "docker"\n    directory: "/tests/integration/./mergemine"\n'
            '    schedule:\n      interval: "weekly"\n    ignore:\n      - dependency-name: "*"\n'
        ),
        1,
    ),
    (
        "mergemine: second entry via relative path",
        T,
        TT.format(
            '\n  - package-ecosystem: "docker"\n    directory: "tests/integration/mergemine"\n'
            '    schedule:\n      interval: "weekly"\n    ignore:\n      - dependency-name: "*"\n'
        ),
        1,
    ),
    (
        "mergemine: rust ignore on a multi-directory entry",
        '    directory: "/tests/integration/mergemine"\n',
        '    directories:\n      - "/tests/integration/mergemine"\n      - "/tests/netwatch-extra"\n',
        1,
    ),
    ("runner: target-branch", T, TT.format('    target-branch: "no-such-branch"\n'), 1),
    ("runner: cooldown", T, TT.format("    cooldown:\n      default-days: 3650\n"), 1),
    (
        "mini-stack: second entry ignoring *",
        M,
        M
        + '\n  - package-ecosystem: "docker-compose"\n    directory: "tests/integration/mini-stack/"\n'
        '    schedule:\n      interval: "weekly"\n    ignore:\n      - dependency-name: "*"\n',
        1,
    ),
    (
        "mergemine: moved into the shared entry without an ignore",
        H
        + '\n    schedule:\n      interval: "weekly"\n    groups:\n      test-harness:\n        patterns: ["*"]\n'
        "      test-harness-security:\n        applies-to: security-updates\n"
        '        patterns: ["*"]\n\n'
        '  - package-ecosystem: "docker"\n    directory: "/tests/integration/mergemine"\n'
        '    schedule:\n      interval: "weekly"\n    groups:\n      test-harness-mergemine:\n'
        '        patterns: ["*"]\n    ignore:\n      - dependency-name: "rust"\n',
        '      - "/tests/runner"\n      - "/tests/integration/mergemine"\n      - "/.config/hadolint"\n'
        '    schedule:\n      interval: "weekly"\n    groups:\n      test-harness:\n        patterns: ["*"]\n'
        "      test-harness-security:\n        applies-to: security-updates\n"
        '        patterns: ["*"]\n',
        1,
    ),
    ("runner: glob directory", '      - "/tests/runner"\n', "      - /tests*runner\n", 1),
    (
        "runner: extra globstar entry ignoring *",
        T,
        TT.format(
            '\n  - package-ecosystem: "docker"\n    directories: [/tests/**/runner]\n'
            '    schedule:\n      interval: "weekly"\n    ignore:\n      - dependency-name: "*"\n'
        ),
        1,
    ),
    (
        "runner: quoted merge key entry ignoring *",
        T,
        TT.format(
            '\n  - package-ecosystem: "docker"\n    "<<": {directory: "/tests/runner"}\n'
            '    schedule:\n      interval: "weekly"\n    ignore:\n      - dependency-name: "*"\n'
        ),
        1,
    ),
    (
        "mini-stack: glob directory",
        '    directory: "/tests/integration/mini-stack"\n',
        "    directory: /tests*mini-stack\n",
        1,
    ),
    ("file: invalid date scalar", R, R[:-1] + "    x-note: 2020-02-30\n\n", 1),
    ("file: empty updates list", "updates:\n", "updates: []\nx-updates:\n", 1),
    ("file: unloadable bool tag", R, R[:-1] + "    x-note: !!bool maybe\n\n", 1),
    ("mini-stack: cooldown", M, M + "    cooldown:\n      default-days: 3650\n", 1),
]


def problems_for(text):
    problems = []
    coverage.check_guarded(text, problems)
    return problems


failures = []
if problems_for(orig):
    failures.append(f"the committed dependabot.yml fails: {problems_for(orig)}")
for name, old, new, want in cases:
    if orig.count(old) != 1:
        failures.append(f"{name}: the anchor text appears {orig.count(old)} times")
        continue
    got = 1 if problems_for(orig.replace(old, new)) else 0
    if got != want:
        failures.append(f"{name}: expected {'a problem' if want else 'no problem'}")
for failure in failures:
    print(f"FAIL: {failure}", file=sys.stderr)
if failures:
    sys.exit(1)
print(f"dependabot guard selftest: {len(cases)} cases pass")
