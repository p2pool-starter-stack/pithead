import os
from pathlib import Path

BUILD_TIME_FILE = Path("/app/BUILD_TIME")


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
        short_commit = full_commit[:7] + dirty
        branch = get("PITHEAD_APPLIANCE_BRANCH")
        build_time = get("PITHEAD_APPLIANCE_BUILD_TIME")
        build_kind = "appliance debug"
    else:
        version = get("PITHEAD_VERSION")
        short_commit = get("PITHEAD_GIT_COMMIT")
        full_commit = get("PITHEAD_GIT_COMMIT_FULL")
        branch = get("PITHEAD_GIT_BRANCH")
        build_time = _image_build_time()
        build_kind = get("PITHEAD_BUILD_KIND")
    version = version.removeprefix("v")

    if not appliance:
        is_release = _flag(env.get("PITHEAD_RELEASE")) or (bool(version) and not short_commit)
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
