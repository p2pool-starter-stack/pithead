bundle_support_cap_py() {
    cat <<'PY'
import collections, datetime, json, os, re, sys, tempfile

HEAD_SHARE = 4
MARKER_ROOM = 512
STAMP = re.compile(rb"^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)")
NO_ENTRIES = b"-- No entries --"
BOOT_STARTS = (b"-- Boot ", b"-- Reboot --")
PODMAN = re.compile(rb" podman\[\d+\]: ")
API_REQUEST = re.compile(rb'"(?:GET|HEAD) /([^"]*)')
API_CONTAINER = re.compile(rb'/containers/[^"/ ]+/json')
EXEC_EVENT = re.compile(rb" container exec(?:_died)? ")
FAILED_EXIT = re.compile(rb"exitCode=[1-9]")


def is_health(line, at):
    i = line.find(b" container health_status ", at)
    return i >= 0 and line.find(b"health_status=healthy", i + 25) >= 0


def is_api(line, at):
    for m in API_REQUEST.finditer(line, at):
        seg = m.group(1)
        if b"/_ping" in seg or API_CONTAINER.search(seg):
            return True
    return False


def is_exec(line, at):
    m = EXEC_EVENT.search(line, at)
    if not m:
        return False
    name = max(line.rfind(b"name=dashboard,"), line.rfind(b"name=dashboard)"))
    return name >= m.end() and not FAILED_EXIT.search(line, name)


ROUTINE = (
    ("podman health checks", is_health),
    ("podman API requests", is_api),
    ("podman exec events", is_exec),
)


def routine_kind(line):
    m = PODMAN.search(line)
    if not m:
        return None
    at = m.end()
    return next((name for name, test in ROUTINE if test(line, at)), None)
RECENT = datetime.timedelta(hours=1)


def stamp_of(line):
    m = STAMP.match(line)
    return m.group(1).decode() if m else None


def allocate(sizes, cap):
    budgets = [0] * len(sizes)
    left = cap
    for done, i in enumerate(sorted(range(len(sizes)), key=sizes.__getitem__)):
        budgets[i] = min(sizes[i], left // (len(sizes) - done))
        left -= budgets[i]
    return budgets


def spool_lines(lines, spool_dir):
    spool = tempfile.TemporaryFile(dir=spool_dir)
    segs = [[0, 0]]
    total_lines = total_bytes = 0
    counts = collections.Counter()
    pending = collections.Counter()
    hour = None
    latest = None

    def put(line):
        spool.write(line)
        segs[-1][0] += 1
        segs[-1][1] += len(line)

    def flush():
        for name in sorted(pending):
            put(
                (
                    "[pithead support bundle: %d routine %s in the hour of %s collapsed to this line]\n"
                    % (pending[name], name, hour or "unknown time")
                ).encode()
            )
        pending.clear()

    for line in lines:
        if line.rstrip(b"\n") == NO_ENTRIES:
            continue
        if not line.startswith(BOOT_STARTS):
            total_lines += 1
        total_bytes += len(line)
        if not line.endswith(b"\n"):
            line += b"\n"
        if line.startswith(BOOT_STARTS) and segs[-1][0]:
            flush()
            segs.append([0, 0])
        stamp = stamp_of(line)
        if stamp:
            latest = stamp
        if stamp and stamp[:13] != hour:
            flush()
            hour = stamp[:13]
        kind = routine_kind(line)
        if kind:
            pending[kind] += 1
            counts[kind] += 1
        else:
            put(line)
    flush()
    return spool, segs, total_lines, total_bytes, counts, latest


def read_segment(spool, nlines):
    for _ in range(nlines):
        yield spool.readline()


def cap_lines(lines, cap, spool_dir=None, keep_recent=True):
    spool, segs, total_lines, total_bytes, counts, latest = spool_lines(lines, spool_dir)
    spool.seek(0)
    sizes = [s[1] for s in segs]
    budgets = sizes if sum(sizes) <= cap else allocate(sizes, max(cap - MARKER_ROOM * len(sizes), 0))
    out, dropped, dropped_lines, dropped_bytes = [], [], 0, 0
    cutoff = None
    if latest and keep_recent:
        try:
            cutoff = (datetime.datetime.strptime(latest, "%Y-%m-%dT%H:%M:%S") - RECENT).strftime("%Y-%m-%dT%H:%M:%S")
        except (ValueError, OverflowError):
            cutoff = None
    for n, ((nlines, size), budget) in enumerate(zip(segs, budgets)):
        if size <= budget:
            out.extend(read_segment(spool, nlines))
            continue
        head_budget = budget // HEAD_SHARE
        kept_head, head_bytes, tail, in_tail = [], 0, collections.deque(), False
        tail_bytes = lost_lines = lost_bytes = 0
        first = last = None
        for line in read_segment(spool, nlines):
            if not in_tail and head_bytes + len(line) <= head_budget:
                kept_head.append(line)
                head_bytes += len(line)
                continue
            in_tail = True
            tail.append(line)
            tail_bytes += len(line)
            while tail_bytes > budget - head_bytes and tail:
                oldest = stamp_of(tail[0])
                if n == len(segs) - 1 and cutoff and oldest and oldest >= cutoff and tail_bytes <= 2 * budget:
                    break
                gone = tail.popleft()
                tail_bytes -= len(gone)
                lost_lines += 1
                lost_bytes += len(gone)
                stamp = stamp_of(gone)
                if stamp:
                    first = first or stamp
                    last = stamp
        out.extend(kept_head)
        if lost_lines:
            dropped.append({"since": first, "until": last, "lines": lost_lines})
            dropped_lines += lost_lines
            dropped_bytes += lost_bytes
            out.append(
                (
                    "[pithead support bundle: %d lines (%d bytes) omitted here%s to keep this file near its %d byte cap; the oldest and newest lines of each boot are kept]\n"
                    % (lost_lines, lost_bytes, " (%s to %s)" % (first, last) if first else "", cap)
                ).encode()
            )
        out.extend(tail)
    spool.close()
    stamps = [s for s in map(stamp_of, out) if s]
    return {
        "out": out,
        "total_lines": total_lines,
        "total_bytes": total_bytes,
        "dropped_lines": dropped_lines,
        "dropped_bytes": dropped_bytes,
        "dropped_ranges": dropped,
        "kept_range": {"since": stamps[0], "until": stamps[-1]} if stamps else None,
        "collapsed": dict(counts),
    }


def state_for(lines, installed, short):
    if lines == 0:
        return "empty" if installed else "missing"
    return "journal_short" if short else "ok"


def stream_cap(dest, cap, meta, installed, short, since, until):
    try:
        r = cap_lines(sys.stdin.buffer, cap, os.path.dirname(os.path.abspath(dest)))
    except OSError as err:
        with open(dest, "wb") as fh:
            fh.write(("[pithead support bundle: this file was not collected, the spool failed: %s]\n" % err.strerror).encode())
        with open(meta, "w") as fh:
            json.dump(
                {
                    "state": "failed",
                    "reason": "spool failed: %s" % err.strerror,
                    "lines": 0,
                    "window": {"since": since, "until": until},
                    "truncated": False,
                    "dropped_lines": 0,
                    "dropped_bytes": 0,
                    "dropped_ranges": [],
                    "kept_range": None,
                    "collapsed": {},
                },
                fh,
            )
        return
    with open(dest, "wb") as fh:
        fh.writelines(r["out"])
    with open(meta, "w") as fh:
        json.dump(
            {
                "state": state_for(r["total_lines"], installed, short),
                "lines": r["total_lines"],
                "window": {"since": since, "until": until},
                "truncated": r["dropped_lines"] > 0,
                "dropped_lines": r["dropped_lines"],
                "dropped_bytes": r["dropped_bytes"],
                "dropped_ranges": r["dropped_ranges"],
                "kept_range": r["kept_range"],
                "collapsed": r["collapsed"],
            },
            fh,
        )


if __name__ == "__main__":
    dest, cap, meta, installed, short, since, until = sys.argv[1:8]
    stream_cap(dest, int(cap), meta, installed == "1", short == "1", since, until)
PY
}

bundle_support_pack_py() {
    cat <<'PY'
import json, os, sys, zipfile

sys.path.insert(0, os.environ["PITHEAD_PACK_CAPDIR"])
import cap

bundle, metadir, info_path, steps_path, zip_out, total_cap = sys.argv[1:7]
total_cap = int(total_cap)
FLOOR = 64 * 1024


def read_meta(rel):
    path = os.path.join(metadir, rel.replace("/", "__") + ".json")
    try:
        with open(path) as fh:
            return path, json.load(fh)
    except (OSError, ValueError):
        return path, None


def files():
    found = []
    for root, _dirs, names in os.walk(bundle):
        for name in names:
            full = os.path.join(root, name)
            found.append((os.path.relpath(full, bundle), full))
    return sorted(found)


def total_size():
    return sum(os.path.getsize(full) for _rel, full in files())


info = json.load(open(info_path))
failures = []
if os.path.exists(steps_path):
    for row in open(steps_path).read().splitlines():
        step, status, reason, elapsed = (row.split("\t") + ["", "", "0"])[:4]
        failures.append({"step": step, "status": status, "reason": reason, "elapsed_seconds": int(elapsed or 0)})

stuck = set()
while total_size() > total_cap:
    candidates = [
        (os.path.getsize(full), rel, full)
        for rel, full in files()
        if rel not in stuck and read_meta(rel)[1] is not None and os.path.getsize(full) > FLOOR
    ]
    if not candidates:
        failures.append({"step": "total-cap", "status": "failed", "reason": "bundle is over the total cap and no file can shrink further"})
        break
    size, rel, full = max(candidates)
    mpath, meta = read_meta(rel)
    target = max(FLOOR, size // 2)
    if target == FLOOR:
        stuck.add(rel)
    try:
        with open(full, "rb") as fh:
            r = cap.cap_lines(fh, target, os.path.dirname(full), False)
    except OSError:
        stuck.add(rel)
        continue
    with open(full, "wb") as fh:
        fh.writelines(r["out"])
    if os.path.getsize(full) >= size:
        stuck.add(rel)
    meta["truncated"] = True
    meta["dropped_lines"] += r["dropped_lines"]
    meta["dropped_bytes"] += r["dropped_bytes"]
    meta["dropped_ranges"] = meta.get("dropped_ranges", []) + r["dropped_ranges"]
    meta["kept_range"] = r["kept_range"]
    with open(mpath, "w") as fh:
        json.dump(meta, fh)

entries = []
for rel, full in files():
    _p, meta = read_meta(rel)
    entry = {"path": rel, "bytes": os.path.getsize(full)}
    if meta is None:
        entry.update(state="ok", window=None, truncated=False, dropped_lines=0, dropped_bytes=0)
    else:
        entry.update(
            state=meta["state"],
            window=meta["window"],
            truncated=meta["truncated"],
            dropped_lines=meta["dropped_lines"],
            dropped_bytes=meta["dropped_bytes"],
            lines=meta["lines"],
            reason=meta.get("reason"),
            kept_range=meta.get("kept_range"),
            dropped_ranges=meta.get("dropped_ranges", []),
            collapsed=meta.get("collapsed", {}),
        )
    entries.append(entry)

manifest = dict(info)
manifest["files"] = entries
manifest["failures"] = failures
with open(os.path.join(bundle, "manifest.json"), "w") as fh:
    json.dump(manifest, fh, indent=2, sort_keys=True)
    fh.write("\n")

fd = os.open(zip_out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "wb") as raw, zipfile.ZipFile(raw, "w", zipfile.ZIP_DEFLATED) as zf:
    for rel, full in files():
        zf.write(full, "bundle/" + rel)
PY
}
