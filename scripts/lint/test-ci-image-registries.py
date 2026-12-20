import pathlib
import re

ROOT = pathlib.Path(".")
HADOLINT_FROM = re.compile(r"(?m)^FROM (\S+)$")
HADOLINT_PIN = re.compile(r"hadolint/hadolint:[\w.-]+@sha256:[0-9a-f]{64}")
HADOLINT_JOB = re.compile(r"(?ms)^  hadolint:\n.*?(?=^  [a-z][\w-]*:|\Z)")
HADOLINT_IMAGE = re.compile(r"(?m)^\s*image=(.+)$")
BUF_REF = re.compile(r"[A-Za-z0-9._/-]*bufbuild/buf:[A-Za-z0-9._-]+(?:@sha256:[0-9a-f]{64})?")
LINT_PROTO = re.compile(r"(?ms)^lint-proto:.*?(?=^[A-Za-z][\w-]*:|\Z)")
MIRRORS = ("mirror.gcr.io/", "ghcr.io/")


def read(path):
    return (ROOT / path).read_text()


def check_hadolint_dockerfile(problems):
    froms = HADOLINT_FROM.findall(read(".config/hadolint/Dockerfile"))
    if len(froms) != 1 or not HADOLINT_PIN.fullmatch(froms[0]):
        problems.append(
            ".config/hadolint/Dockerfile must keep one bare digest-pinned hadolint FROM: "
            "Dependabot tracks the bare Docker Hub name, and a registry host prefix "
            "would silently drop the digest channel"
        )


def check_hadolint_job(problems):
    job = HADOLINT_JOB.search(read(".github/workflows/ci.yml"))
    if job is None:
        problems.append("ci.yml carries no hadolint job")
        return
    body = job.group(0)
    steps = re.split(r"(?m)^      - ", body)[1:]
    pulls = [step for step in steps if "docker pull" in step]
    runs = [step for step in steps if "docker run" in step]
    if not pulls:
        problems.append("the hadolint job must pull its image as its own step before linting")
    else:
        pull = pulls[0]
        if pull in runs:
            problems.append(
                "the hadolint job's image pull must be its own step, apart from docker run"
            )
        elif runs and steps.index(pull) > steps.index(runs[0]):
            problems.append("the hadolint job's image pull must come before its docker run")
        if "::error::" not in pull:
            problems.append("a failed hadolint image pull must be annotated in the pull step")
    values = HADOLINT_IMAGE.findall(body)
    if not values:
        problems.append("the hadolint job must derive its image from .config/hadolint/Dockerfile")
    for value in values:
        if not value.lstrip('"').startswith(MIRRORS):
            problems.append(
                "the hadolint job's image must pull through a mirror or ghcr, not Docker Hub: "
                + value
            )
        elif ".config/hadolint/Dockerfile" not in value:
            problems.append(
                "the hadolint job's image must be derived from .config/hadolint/Dockerfile: "
                + value
            )


def check_buf_refs(path, text, problems):
    refs = BUF_REF.findall(text)
    if not refs:
        problems.append(f"{path}: no buf image reference left for the gate to check")
        return
    for ref in refs:
        if not ref.startswith(MIRRORS):
            problems.append(
                f"{path}: the buf image must pull through a mirror or ghcr, not Docker Hub: {ref}"
            )


def check_lint_proto(makefile, problems):
    target = LINT_PROTO.search(makefile)
    if target is None:
        problems.append("the Makefile carries no lint-proto target")
        return
    body = target.group(0)
    if "docker pull" not in body:
        problems.append("lint-proto must pull the buf image before running buf")
    if "$(BUF_IMAGE)" not in body and "bufbuild/buf" not in body:
        problems.append("lint-proto must run the pinned buf image")


def main():
    problems = []
    makefile = read("Makefile")
    check_hadolint_dockerfile(problems)
    check_hadolint_job(problems)
    check_buf_refs("Makefile", makefile, problems)
    check_buf_refs("scripts/watch/pin-watch.sh", read("scripts/watch/pin-watch.sh"), problems)
    check_lint_proto(makefile, problems)
    if problems:
        for problem in problems:
            print(f"ci image registries: {problem}")
        raise SystemExit(1)
    print("ci image registries: lint images pull through a mirror; a failed pull stands alone")


if __name__ == "__main__":
    main()
