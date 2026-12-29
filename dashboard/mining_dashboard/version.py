import os
import re
from pathlib import Path

BUILD_TIME_FILE = Path("/app/BUILD_TIME")
SENSITIVE_BRANCH = re.compile(
    "|".join(
        (
            r"@",
            r"(?<!\d)(?<!\bv)\d{1,3}(?P<sep>[._-])\d{1,3}(?P=sep)\d{1,3}(?P=sep)\d{1,3}",
            r"(?<![a-z0-9])(?:[23][0-9a-f]{3}|f[cde][0-9a-f]{2})-(?=[a-f]*\d|-)"
            r"[0-9a-f]{0,4}(?:-[0-9a-f]{0,4}){3,}(?![a-z0-9])",
            r"(?<![a-z0-9])(?:[23][0-9a-f]{3}|f[cde][0-9a-f]{2})(?:-[0-9a-f]{1,4})*"
            r"--[0-9a-f]{1,4}(?![a-z0-9])",
            r"\.[a-z]",
            r"(?:^|/)(?:home|users|root)/",
            r"[a-z0-9]{20,}",
            r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}",
            r"(?<![a-z])(?:glpat|sk|xox[a-z])-[a-z0-9_-]{16,}",
        )
    ),
    re.IGNORECASE,
)
RELEASE_CUT_BRANCH = re.compile(r"release/[0-9a-f]{40}")


def _flag(value):
    return (value or "").strip().lower() in ("1", "true", "yes", "on")


def _image_build_time():
    try:
        return BUILD_TIME_FILE.read_text().strip()
    except OSError:
        return ""


def resolve_version(env=None):
    env = os.environ if env is None else env

    def get(name):
        return (env.get(name) or "").strip()

    appliance = get("PITHEAD_APPLIANCE_COMMIT")
    if appliance:
        full_commit, dirty, _ = appliance.partition("-dirty")
        version = get("PITHEAD_APPLIANCE_VERSION")
        commit = full_commit
        branch = get("PITHEAD_APPLIANCE_BRANCH")
        build_time = get("PITHEAD_APPLIANCE_BUILD_TIME")
        build_kind = "appliance debug"
    else:
        version = get("PITHEAD_VERSION")
        commit, dirty, _ = get("PITHEAD_GIT_COMMIT").partition("-dirty")
        full_commit = get("PITHEAD_GIT_COMMIT_FULL")
        branch = get("PITHEAD_GIT_BRANCH")
        build_time = _image_build_time()
        build_kind = get("PITHEAD_BUILD_KIND")
    version = version.removeprefix("v")
    short_commit = commit[:7] + dirty
    if SENSITIVE_BRANCH.search(branch) and not RELEASE_CUT_BRANCH.fullmatch(branch):
        branch = "[hidden]"

    if not appliance:
        is_release = _flag(env.get("PITHEAD_RELEASE")) or (
            bool(version) and not short_commit and build_kind != "DIY source"
        )
        if is_release and version:
            return {"text": f"v{version}", "title": f"Pithead release v{version}", "dev": False}

    footer = {
        "footer_commit": full_commit,
        "footer_branch": branch,
        "footer_version": version,
        "footer_build_time": build_time,
        "footer_kind": build_kind,
        "footer_slot": get("PITHEAD_BUILD_SLOT"),
    }
    detail = branch or short_commit
    return {
        "text": f"dev@{short_commit}" if short_commit else "dev build",
        "title": f"Dev build ({detail})" if detail else "Dev build",
        "dev": True,
        **{key: value for key, value in footer.items() if value},
    }
