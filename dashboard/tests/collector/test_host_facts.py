import os

import pytest

from mining_dashboard.collector import host_facts, system
from mining_dashboard.config import config
from mining_dashboard.service.host_resources import build_host_resources

FIELDS = {
    "os_name": str,
    "os_version": str,
    "image_version": str,
    "kernel": str,
    "arch": str,
    "cpu_model": str,
    "cpu_cores": int,
    "cpu_mhz": int,
    "memory_total_bytes": int,
    "gpus": list,
    "hardware_model": str,
    "uptime_seconds": int,
    "boot_time": int,
    "lan_ips": list,
    "locale": str,
    "timezone": str,
    "power": str,
}


def put(root, path, text):
    target = root / path
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(text)
    return target


def cpuinfo(cores, threads=2):
    return "".join(
        f"processor\t: {core * threads + thread}\nmodel name\t: Example CPU 9000\n"
        f"cpu MHz\t\t: 1200.4\nphysical id\t: 0\ncore id\t\t: {core}\n\n"
        for core in range(cores)
        for thread in range(threads)
    )


@pytest.fixture
def host(tmp_path, monkeypatch):
    proc, sysfs, etc = tmp_path / "proc", tmp_path / "sys", tmp_path / "host-etc"
    for name, path in (("PROC", proc), ("SYS", sysfs), ("HOST_ETC", etc)):
        monkeypatch.setattr(host_facts, name, str(path))
    monkeypatch.setattr(host_facts, "_cache", None)
    monkeypatch.setattr(host_facts, "detect_host_ipv4", lambda: "192.168.9.10")
    monkeypatch.setattr(config, "OS_UPDATE_STATE_PATH", str(tmp_path / "os-update-state.json"))
    monkeypatch.setenv("PITHEAD_VERSION", "v2.1.3")
    put(etc, "os-release", 'PRETTY_NAME="Ubuntu 24.04"\nNAME="Ubuntu"\nVERSION_ID="24.04"\n')
    put(etc, "locale", 'LANG="en_GB.UTF-8"\nLC_ALL=\n')
    put(
        proc,
        "self/mountinfo",
        f"41 30 8:1 /usr/share/zoneinfo/Europe/Berlin {etc}/localtime ro - ext4 /dev/sda1 ro\n",
    )
    put(proc, "cpuinfo", cpuinfo(4))
    put(proc, "meminfo", "MemTotal: 1000 kB\nSwapTotal: 400 kB\nSwapFree: 100 kB\n")
    put(proc, "uptime", "3661.20 100.00\n")
    put(proc, "stat", "cpu 1 2 3 4\nbtime 1700000000\n")
    put(
        proc,
        "net/dev",
        "head\nhead\n"
        "    lo: 5 0 0 0 0 0 0 0 5 0 0 0 0 0 0 0\n"
        "  eth0: 111 0 0 0 0 0 0 0 222 0 0 0 0 0 0 0\n"
        "enx001122334455: 3 0 0 0 0 0 0 0 4 0 0 0 0 0 0 0\n"
        "veth12ab: 9 0 0 0 0 0 0 0 9 0 0 0 0 0 0 0\n",
    )
    for nic in ("eth0", "enx001122334455"):
        (sysfs / "class/net" / nic / "device").mkdir(parents=True)
    (sysfs / "class/net/veth12ab").mkdir()
    put(sysfs, "devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq", "4500000\n")
    put(sysfs, "class/dmi/id/sys_vendor", "Example Corp\n")
    put(sysfs, "class/dmi/id/product_name", "Box 1\n")
    for index, (klass, vendor, device) in enumerate(
        (("0x030000", "0x8086", "0x46a6"), ("0x020000", "0x8086", "0x15f3"))
    ):
        base = f"bus/pci/devices/0000:00:0{index}.0"
        put(sysfs, f"{base}/class", klass)
        put(sysfs, f"{base}/vendor", vendor)
        put(sysfs, f"{base}/device", device)
    for name, kind, scope, status in (
        ("AC", "Mains", None, None),
        ("hid-mouse", "Battery", "Device", "Full"),
        ("BAT0", "Battery", None, "Discharging"),
    ):
        put(sysfs, f"class/power_supply/{name}/type", kind)
        if scope:
            put(sysfs, f"class/power_supply/{name}/scope", scope)
        if status:
            put(sysfs, f"class/power_supply/{name}/status", status)
    put(sysfs, "class/hwmon/hwmon0/name", "coretemp\n")
    put(sysfs, "class/hwmon/hwmon0/temp1_input", "45500\n")
    put(sysfs, "class/hwmon/hwmon0/temp1_label", "Package id 0\n")
    put(sysfs, "class/hwmon/hwmon1/name", "nvme\n")
    put(sysfs, "class/hwmon/hwmon1/temp1_input", "30000\n")
    put(sysfs, "class/hwmon/hwmon2/name", "nvme\n")
    put(sysfs, "class/hwmon/hwmon2/temp1_input", "31000\n")
    put(sysfs, "class/hwmon/hwmon2/temp2_input", "999000\n")
    (tmp_path / "os-update-state.json").write_text('{"step":"idle"}')
    return tmp_path


def test_every_field_is_read_with_its_type(host):
    facts = host_facts.system_info()
    assert set(facts) == set(FIELDS)
    for name, kind in FIELDS.items():
        assert isinstance(facts[name], kind), (name, facts[name])
    assert facts == {
        "os_name": "Ubuntu",
        "os_version": "24.04",
        "image_version": "2.1.3",
        "kernel": os.uname().release,
        "arch": os.uname().machine,
        "cpu_model": "Example CPU 9000",
        "cpu_cores": 4,
        "cpu_mhz": 4500,
        "memory_total_bytes": 1024000,
        "gpus": ["Intel [8086:46a6]"],
        "hardware_model": "Example Corp Box 1",
        "uptime_seconds": 3661,
        "boot_time": 1700000000,
        "lan_ips": ["192.168.9.10"],
        "locale": "en_GB.UTF-8",
        "timezone": "Europe/Berlin",
        "power": "discharging",
    }


def test_missing_files_read_as_null(tmp_path, monkeypatch):
    for name in ("PROC", "SYS", "HOST_ETC"):
        monkeypatch.setattr(host_facts, name, str(tmp_path / "absent"))
    monkeypatch.setattr(host_facts, "_cache", None)
    monkeypatch.setattr(host_facts, "detect_host_ipv4", lambda: None)
    monkeypatch.setattr(config, "OS_UPDATE_STATE_PATH", str(tmp_path / "absent"))
    facts = host_facts.system_info()
    assert {name for name, value in facts.items() if value is not None} == {"kernel", "arch"}
    assert host_facts.temperatures() == {}
    assert host_facts.network() is None
    assert host_facts.uptime_seconds() is None


def test_unmounted_host_files_never_yield_a_value(host):
    put(host, "host-etc/os-release", "")
    put(host, "host-etc/locale", "")
    put(
        host,
        "proc/self/mountinfo",
        f"41 30 0:5 /null {host}/host-etc/localtime ro - devtmpfs d ro\n",
    )
    facts = host_facts.system_info()
    assert [facts[k] for k in ("os_name", "os_version", "locale", "timezone")] == [None] * 4


def test_public_address_is_not_a_lan_address(host, monkeypatch):
    monkeypatch.setattr(host_facts, "detect_host_ipv4", lambda: "8.8.8.8")
    assert host_facts.system_info()["lan_ips"] is None


def test_image_version_is_appliance_only(host):
    (host / "os-update-state.json").unlink()
    assert host_facts.system_info()["image_version"] is None


def test_placeholder_firmware_strings_are_dropped(host):
    put(host, "sys/class/dmi/id/sys_vendor", "To Be Filled By O.E.M.\n")
    put(host, "sys/class/dmi/id/product_name", "Default string\n")
    assert host_facts.system_info()["hardware_model"] is None


def test_strings_and_arrays_are_capped(host):
    put(host, "host-etc/os-release", "NAME=" + "x" * 1000 + "\n")
    for index in range(40):
        base = f"sys/bus/pci/devices/0000:10:{index:02d}.0"
        put(host, f"{base}/class", "0x030000")
    facts = host_facts.system_info()
    assert len(facts["os_name"]) == host_facts.STRING_CAP
    assert len(facts["gpus"]) == host_facts.ARRAY_CAP


def test_collection_is_cached_for_the_refresh_interval(host):
    assert host_facts.system_info(now=100)["uptime_seconds"] == 3661
    put(host, "proc/uptime", "5000.00 1.00\n")
    assert host_facts.system_info(now=159.9)["uptime_seconds"] == 3661
    assert host_facts.system_info(now=160)["uptime_seconds"] == 5000


def test_sensor_and_interface_labels_are_unique_and_carry_no_mac(host):
    assert host_facts.temperatures() == {
        "coretemp Package id 0": 45.5,
        "nvme temp1": 30.0,
        "nvme temp1 2": 31.0,
    }
    assert host_facts.network() == {"eth0": (111, 222), "enxx": (3, 4)}


def test_thermal_zones_are_used_when_no_hwmon_sensor_reads(host):
    for entry in (host / "sys/class/hwmon").glob("*/temp*_input"):
        entry.unlink()
    put(host, "sys/class/thermal/thermal_zone0/type", "x86_pkg_temp\n")
    put(host, "sys/class/thermal/thermal_zone0/temp", "52000\n")
    assert host_facts.temperatures() == {"x86_pkg_temp": 52.0}


def test_filesystems_report_size_and_available_and_skip_missing(tmp_path, monkeypatch):
    monkeypatch.setattr(
        host_facts, "FILESYSTEMS", {"data": str(tmp_path), "p2pool-stats": str(tmp_path / "no")}
    )
    found = host_facts.filesystems()
    assert list(found) == ["data"]
    size, avail = found["data"]
    assert 0 <= avail <= size


def test_swap_and_temperature_fill_the_host_resource_slots(host, monkeypatch):
    monkeypatch.setattr(system, "_resource_samples", {})
    system.get_swap_usage()
    system.get_temperatures()
    resources = build_host_resources(system.get_host_resource_samples(), [])
    assert resources["swap"]["value"] == {"total": 409600, "used": 307200}
    assert resources["temperature"]["value"]["coretemp Package id 0"] == 45.5
    put(host, "proc/meminfo", "SwapTotal: 0 kB\nSwapFree: 0 kB\n")
    system.get_swap_usage()
    swap = build_host_resources(system.get_host_resource_samples(), [])["swap"]
    assert (swap["state"], swap["value"]) == ("available", {"total": 0, "used": 0})


def test_unreadable_swap_and_no_sensor_are_unavailable(tmp_path, monkeypatch):
    for name in ("PROC", "SYS"):
        monkeypatch.setattr(host_facts, name, str(tmp_path / "absent"))
    monkeypatch.setattr(system, "_resource_samples", {})
    system.get_swap_usage()
    system.get_temperatures()
    resources = build_host_resources(system.get_host_resource_samples(), [])
    assert resources["swap"]["reason"] == "read_failed"
    assert resources["temperature"]["reason"] == "no_sensors"
    assert resources["temperature"]["value"] is None
