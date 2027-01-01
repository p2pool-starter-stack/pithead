import ipaddress
import os
import re
import shutil
import time

from mining_dashboard.config import config
from mining_dashboard.helper.utils import detect_host_ipv4

PROC = "/proc"
SYS = "/sys"
HOST_ETC = "/host-etc"
REFRESH_SECONDS = 60
STRING_CAP = 256
ARRAY_CAP = 16
SENSOR_CAP = 64
FILESYSTEMS = {"data": config.DISK_PATH, "p2pool-stats": config.BASE_STATS_DIR}

_PCI_VENDORS = {
    "1002": "AMD",
    "10de": "NVIDIA",
    "1234": "QEMU",
    "15ad": "VMware",
    "1a03": "ASPEED",
    "1af4": "virtio",
    "8086": "Intel",
}
_DMI_PLACEHOLDERS = {
    "default string",
    "none",
    "not applicable",
    "not specified",
    "o.e.m.",
    "system manufacturer",
    "system product name",
    "to be filled by o.e.m.",
    "unknown",
}
_cache = None


def _read(path):
    with open(path, encoding="utf-8", errors="replace") as handle:
        return handle.read()


def _text(path) -> str | None:
    try:
        return _read(path).strip() or None
    except OSError:
        return None


def _names(path) -> list[str] | None:
    try:
        return sorted(os.listdir(path))
    except OSError:
        return None


def _shell_value(name, key):
    for line in _read(f"{HOST_ETC}/{name}").splitlines():
        found, separator, value = line.strip().partition("=")
        if separator and found == key:
            return value.strip().strip("\"'") or None
    return None


def _timezone():
    for line in _read(f"{PROC}/self/mountinfo").splitlines():
        fields = line.split()
        if len(fields) > 4 and fields[4] == f"{HOST_ETC}/localtime":
            _, found, zone = fields[3].rpartition("/zoneinfo/")
            return zone.removeprefix("posix/") or None if found else None
    return None


def _cpu_blocks():
    blocks = []
    for block in _read(f"{PROC}/cpuinfo").split("\n\n"):
        pairs = (line.partition(":") for line in block.splitlines())
        fields = {key.strip(): value.strip() for key, separator, value in pairs if separator}
        if "processor" in fields:
            blocks.append(fields)
    return blocks


def _cpu_model():
    return next((b["model name"] for b in _cpu_blocks() if b.get("model name")), None)


def _cpu_cores():
    blocks = _cpu_blocks()
    cores = {(b["physical id"], b["core id"]) for b in blocks if "core id" in b}
    return len(cores) or len(blocks) or None


def _cpu_mhz():
    ceiling = _text(f"{SYS}/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq")
    if ceiling:
        return round(int(ceiling) / 1000)
    return next((round(float(b["cpu MHz"])) for b in _cpu_blocks() if "cpu MHz" in b), None)


def meminfo_bytes(*keys):
    found = {}
    for line in _read(f"{PROC}/meminfo").splitlines():
        key, _, rest = line.partition(":")
        if key in keys:
            parts = rest.split()
            if len(parts) != 2 or parts[1] != "kB":
                raise ValueError(key)
            found[key] = int(parts[0]) * 1024
    return [found[key] for key in keys]


def uptime_seconds() -> int | None:
    try:
        return int(float(_read(f"{PROC}/uptime").split()[0]))
    except (OSError, ValueError, IndexError):
        return None


def _boot_time():
    for line in _read(f"{PROC}/stat").splitlines():
        if line.startswith("btime "):
            return int(line.split()[1])
    return None


def _gpus():
    root = f"{SYS}/bus/pci/devices"
    gpus = []
    for device in sorted(os.listdir(root)):
        if not (_text(f"{root}/{device}/class") or "").startswith("0x03"):
            continue
        vendor = (_text(f"{root}/{device}/vendor") or "").removeprefix("0x")
        model = (_text(f"{root}/{device}/device") or "").removeprefix("0x")
        gpus.append(f"{_PCI_VENDORS.get(vendor, 'Unknown vendor')} [{vendor}:{model}]")
    return gpus


def _hardware_model():
    parts = []
    for name in ("sys_vendor", "product_name"):
        value = _text(f"{SYS}/class/dmi/id/{name}")
        if value and value.lower() not in _DMI_PLACEHOLDERS:
            parts.append(value)
    return " ".join(parts) or None


def _power():
    root = f"{SYS}/class/power_supply"
    for supply in _names(root) or []:
        if _text(f"{root}/{supply}/type") != "Battery":
            continue
        if _text(f"{root}/{supply}/scope") == "Device":
            continue
        status = _text(f"{root}/{supply}/status")
        return status.lower() if status else None
    return None


def _lan_ips():
    address = detect_host_ipv4()
    if address and ipaddress.ip_address(address).is_private:
        return [address]
    return None


def _image_version():
    if not os.path.isfile(config.OS_UPDATE_STATE_PATH):
        return None
    return (os.environ.get("PITHEAD_VERSION") or "").strip().removeprefix("v") or None


_FIELDS = {
    "os_name": lambda: _shell_value("os-release", "NAME"),
    "os_version": lambda: _shell_value("os-release", "VERSION_ID"),
    "image_version": _image_version,
    "kernel": lambda: os.uname().release,
    "arch": lambda: os.uname().machine,
    "cpu_model": _cpu_model,
    "cpu_cores": _cpu_cores,
    "cpu_mhz": _cpu_mhz,
    "memory_total_bytes": lambda: meminfo_bytes("MemTotal")[0],
    "gpus": _gpus,
    "hardware_model": _hardware_model,
    "uptime_seconds": uptime_seconds,
    "boot_time": _boot_time,
    "lan_ips": _lan_ips,
    "locale": lambda: _shell_value("locale", "LANG"),
    "timezone": _timezone,
    "power": _power,
}


def _capped(value):
    if isinstance(value, str):
        return value[:STRING_CAP]
    if isinstance(value, list):
        return [_capped(item) for item in value[:ARRAY_CAP]]
    return value


def _collect():
    facts = {}
    for name, read in _FIELDS.items():
        try:
            facts[name] = _capped(read())
        except (OSError, ValueError, IndexError, KeyError):
            facts[name] = None
    return facts


def system_info(now=None):
    global _cache
    now = time.monotonic() if now is None else now
    if _cache is None or not 0 <= now - _cache[0] < REFRESH_SECONDS:
        _cache = (now, _collect())
    return dict(_cache[1])


def _label(text, taken):
    base = re.sub(r"[^A-Za-z0-9 _.+-]", "_", re.sub(r"[0-9a-fA-F]{12,}", "x", text))[:64]
    label, copy = base, 1
    while label in taken:
        copy += 1
        label = f"{base} {copy}"
    return label


def _celsius(path) -> float | None:
    try:
        value = int(_read(path)) / 1000
    except (OSError, ValueError):
        return None
    return value if -40 <= value <= 150 else None


def temperatures():
    readings = {}
    hwmon = f"{SYS}/class/hwmon"
    for device in _names(hwmon) or []:
        chip = _text(f"{hwmon}/{device}/name") or device
        for entry in _names(f"{hwmon}/{device}") or []:
            match = re.fullmatch(r"temp(\d+)_input", entry)
            value = _celsius(f"{hwmon}/{device}/{entry}") if match else None
            if value is None or len(readings) >= SENSOR_CAP:
                continue
            sensor = _text(f"{hwmon}/{device}/temp{match[1]}_label") or f"temp{match[1]}"
            readings[_label(f"{chip} {sensor}", readings)] = value
    if readings:
        return readings
    thermal = f"{SYS}/class/thermal"
    for zone in _names(thermal) or []:
        if not zone.startswith("thermal_zone"):
            continue
        value = _celsius(f"{thermal}/{zone}/temp")
        if value is not None and len(readings) < SENSOR_CAP:
            readings[_label(_text(f"{thermal}/{zone}/type") or zone, readings)] = value
    return readings


def filesystems():
    found = {}
    for mount, path in FILESYSTEMS.items():
        try:
            usage = shutil.disk_usage(path)
        except OSError:
            continue
        if usage.total > 0:
            found[mount] = (usage.total, usage.free)
    return found


def network() -> dict[str, tuple[int, int]] | None:
    try:
        lines = _read(f"{PROC}/net/dev").splitlines()[2:]
    except OSError:
        return None
    found = {}
    for line in lines:
        name, _, counters = line.partition(":")
        name, values = name.strip(), counters.split()
        if len(values) < 9 or not os.path.exists(f"{SYS}/class/net/{name}/device"):
            continue
        if len(found) < ARRAY_CAP and values[0].isdigit() and values[8].isdigit():
            found[_label(name, found)] = (int(values[0]), int(values[8]))
    return found
