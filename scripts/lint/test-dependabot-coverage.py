import glob
import pathlib
import posixpath
import re
import sys

try:
    import yaml
except ImportError:
    sys.exit("test-dependabot-coverage.py needs PyYAML (python3-yaml)")

ROOT = pathlib.Path(".")
ENTRY = re.compile(r'(?m)^  - package-ecosystem: "([a-z-]+)"\n')
DIR_LIST_ITEM = re.compile(r'^\s{6}- "(/[^"]+)"$', re.M)
DIR_SINGLE = re.compile(r'^\s*directory: "(/[^"]*)"$', re.M)
COPY_FROM = re.compile(r"--from=([^\s]+)")
LABELS_KEY = re.compile(r"(?m)^    labels:")
GUARDED_KEYS = {"package-ecosystem", "directory", "directories", "schedule", "groups", "ignore"}
UV_STAGE = re.compile(r"(?m)^FROM ghcr\.io/astral-sh/uv:[0-9][^\s]* AS uv$")


def read(path):
    return (ROOT / path).read_text()


def entries(text):
    parts = ENTRY.split(text)
    return list(zip(parts[1::2], parts[2::2], strict=True))


def directories(body):
    return DIR_SINGLE.findall(body) + DIR_LIST_ITEM.findall(body)


def repeated_key(node, seen):
    if id(node) in seen:
        return None
    seen.add(id(node))
    if isinstance(node, yaml.MappingNode):
        if any(
            key.tag == "tag:yaml.org,2002:merge" or getattr(key, "value", None) == "<<"
            for key, _ in node.value
        ):
            return "<<"
        keys = [key.value for key, _ in node.value if isinstance(key, yaml.ScalarNode)]
        for index, key in enumerate(keys):
            if key in keys[:index]:
                return key
        children = [child for pair in node.value for child in pair]
    elif isinstance(node, yaml.SequenceNode):
        children = node.value
    else:
        return None
    for child in children:
        found = repeated_key(child, seen)
        if found is not None:
            return found
    return None


def parsed_updates(text, problems):
    try:
        repeated = repeated_key(yaml.compose(text, Loader=yaml.SafeLoader), set())
        config = yaml.safe_load(text)
    except (yaml.YAMLError, ValueError, RecursionError) as error:
        problems.append(f"dependabot.yml does not parse: {error}")
        return []
    if repeated is not None:
        problems.append(f"dependabot.yml repeats or merges the key {repeated!r} in one mapping")
        return []
    updates = config.get("updates") if isinstance(config, dict) else None
    if not isinstance(updates, list) or not all(isinstance(u, dict) for u in updates):
        problems.append("dependabot.yml must hold an `updates` list of mappings")
        return []
    return updates


def parsed_directories(update):
    listed = update.get("directories") or []
    single = [update["directory"]] if "directory" in update else []
    return single + (listed if isinstance(listed, list) else [listed])


def normalised(directory):
    return "/" + posixpath.normpath(directory).lstrip("/") if isinstance(directory, str) else None


def covers(update, target):
    return target in map(normalised, parsed_directories(update))


def narrowed(update):
    return not set(update) <= GUARDED_KEYS


def check_guarded(text, problems):
    updates = parsed_updates(text, problems)
    if not updates:
        return

    for update in updates:
        if update.get("package-ecosystem") in ("docker", "docker-compose") and any(
            not isinstance(d, str) or any(c in d for c in "*?[]{}")
            for d in parsed_directories(update)
        ):
            problems.append("docker and docker-compose entries must list literal directories")

    def covering(ecosystem, target):
        return [u for u in updates if u.get("package-ecosystem") == ecosystem and covers(u, target)]

    runner = covering("docker", "/tests/runner")
    if not runner or any("ignore" in u or narrowed(u) for u in runner):
        problems.append("/tests/runner must sit in a docker entry without an ignore block")
    mergemine = covering("docker", "/tests/integration/mergemine")
    if len(mergemine) != 1 or not all(
        not narrowed(u)
        and [normalised(d) for d in parsed_directories(u)] == ["/tests/integration/mergemine"]
        and u.get("ignore", [{"dependency-name": "rust"}]) == [{"dependency-name": "rust"}]
        for u in mergemine
    ):
        problems.append(
            "/tests/integration/mergemine must sit alone in one docker entry that ignores at most the rust builder"
        )
    mini = covering("docker-compose", "/tests/integration/mini-stack")
    if len(mini) != 1:
        problems.append(
            "exactly one docker-compose entry for /tests/integration/mini-stack must exist"
        )
        return
    rules = mini[0].get("ignore", [])
    if (
        narrowed(mini[0])
        or not isinstance(rules, list)
        or not all(
            isinstance(rule, dict) and rule.get("dependency-name") == "pithead-dashboard"
            for rule in rules
        )
    ):
        problems.append(
            "the mini-stack docker-compose entry may ignore only the locally built pithead-dashboard image"
        )


def manifest_ok(ecosystem, directory):
    if "*" in directory:
        matched = [pathlib.Path(p) for p in glob.glob(f".{directory}")]
        if not matched:
            return f"{ecosystem} directory glob {directory} matches no directory"
    else:
        matched = [pathlib.Path(f".{directory}")]
    for path in matched:
        if ecosystem == "docker" and not (path / "Dockerfile").is_file():
            return f"docker entry {directory} has no Dockerfile"
        if ecosystem == "docker-compose" and not (
            list(path.glob("docker-compose*.y*ml")) or list(path.glob("compose*.y*ml"))
        ):
            return f"docker-compose entry {directory} has no compose file"
        if ecosystem == "github-actions" and path == pathlib.Path("."):
            if not (ROOT / ".github/workflows").is_dir():
                return "github-actions root entry has no .github/workflows"
        if ecosystem == "github-actions" and path != pathlib.Path("."):
            if not ((path / "action.yml").is_file() or (path / "action.yaml").is_file()):
                return f"github-actions entry {directory} has no action.yml"
        if ecosystem == "pre-commit" and not (path / ".pre-commit-config.yaml").is_file():
            return f"pre-commit entry {directory} has no .pre-commit-config.yaml"
        if ecosystem == "uv" and not (path / "pyproject.toml").is_file():
            return f"uv entry {directory} has no pyproject.toml"
        if ecosystem == "gomod" and not (path / "go.mod").is_file():
            return f"gomod entry {directory} has no go.mod"
        if ecosystem == "npm" and not (path / "package.json").is_file():
            return f"npm entry {directory} has no package.json"
    return None


def check_entries(text, problems):
    rows = entries(text)
    by_eco = {}
    for ecosystem, body in rows:
        by_eco.setdefault(ecosystem, []).append(body)
    if LABELS_KEY.search(text):
        problems.append("entries must keep the default `dependencies` label (no labels: key)")
    actions = by_eco.get("github-actions", [])
    if not any("/.github/actions/*" in directories(body) for body in actions):
        problems.append("github-actions must cover the composite actions via /.github/actions/*")
    dockers = by_eco.get("docker", [])
    if not any("/build/cosign" in directories(body) for body in dockers):
        problems.append("/build/cosign must sit in a docker entry: it is the verifier image's pin")
    gomods = [d for body in by_eco.get("gomod", []) for d in directories(body)]
    for name in ("/os/rootfs/tools/compose", "/os/rootfs/tools/cosign"):
        if name not in gomods:
            problems.append(f"{name} must sit in a gomod entry")
    compose = by_eco.get("docker-compose", [])
    if not any("/" in directories(body) for body in compose):
        problems.append("the root docker-compose.yml entry must stay in place")
    if not any(directories(body) == ["/"] for body in by_eco.get("pre-commit", [])):
        problems.append("a pre-commit entry for / must exist")
    for ecosystem, body in rows:
        for directory in directories(body):
            problem = manifest_ok(ecosystem, directory)
            if problem:
                problems.append(problem)


def check_hadolint_pin(text, problems):
    rows = entries(text)
    if not any("/.config/hadolint" in directories(body) for eco, body in rows if eco == "docker"):
        problems.append("/.config/hadolint must sit in a docker entry")
    if not any("/.config" in directories(body) for eco, body in rows if eco == "npm"):
        problems.append("/.config must have an npm entry for the lint tool lockfile")
    froms = re.findall(r"(?m)^FROM (\S+)$", read(".config/hadolint/Dockerfile"))
    if len(froms) != 1 or not re.fullmatch(
        r"[a-z0-9./_-]+(:[\w.-]+)?@sha256:[0-9a-f]{64}", froms[0]
    ):
        problems.append(".config/hadolint/Dockerfile must have one digest-pinned FROM")
    ci = read(".github/workflows/ci.yml")
    if ".config/hadolint/Dockerfile" not in ci or "hadolint/hadolint" in ci:
        problems.append("ci.yml must read the hadolint image from .config/hadolint/Dockerfile")


def check_rootfs(text, problems):
    if "go env GOVERSION" not in text:
        problems.append(
            "os/rootfs go-version guards must read `go env GOVERSION` from the builder image"
        )
    if "go1." in text:
        problems.append("os/rootfs must not hard-code a go1.x toolchain literal")


def check_uv_stage(text, name, problems):
    if not UV_STAGE.search(text):
        problems.append(
            f"{name} must pin uv as a named `FROM ghcr.io/astral-sh/uv:<pin> AS uv` stage"
        )
    if "--from=uv " not in text:
        problems.append(f"{name} must COPY --from=uv")


def check_copy_from(dockerfiles, problems):
    for path in dockerfiles:
        for ref in COPY_FROM.findall(re.sub(r"(?m)^\s*#.*$", "", path.read_text())):
            if "/" in ref or "." in ref:
                problems.append(
                    f"{path}: COPY --from={ref} is an image reference; Dependabot only reads FROM"
                )


def main():
    problems = []
    check_entries(read(".github/dependabot.yml"), problems)
    check_guarded(read(".github/dependabot.yml"), problems)
    check_hadolint_pin(read(".github/dependabot.yml"), problems)
    check_rootfs(read("os/rootfs/Dockerfile"), problems)
    check_uv_stage(read("dashboard/Dockerfile"), "dashboard/Dockerfile", problems)
    check_uv_stage(read("tests/runner/Dockerfile"), "tests/runner/Dockerfile", problems)
    dockerfiles = [
        p for p in sorted(ROOT.rglob("Dockerfile*")) if ".git" not in p.parts and p.is_file()
    ]
    check_copy_from(dockerfiles, problems)
    if problems:
        for problem in problems:
            print(f"dependabot coverage: {problem}")
        raise SystemExit(1)
    print("dependabot coverage: all surfaces tracked, no Dependabot-invisible pins")


if __name__ == "__main__":
    main()
