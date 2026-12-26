"""Exercise disposable copies only. No production test switches or real DKMS."""
import os
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import shutil
import subprocess
import tempfile

if not __debug__:
    raise RuntimeError("Run with assertions enabled")

ROOT = Path(__file__).resolve().parents[1]
BASH = shutil.which("bash") if os.name != "nt" else r"C:\Program Files\Git\bin\bash.exe"
INPUTS = ("d30_hwmon.c", "Makefile", "dkms.conf")
BOOT = "etc/modules-load.d/d30_hwmon.conf"
LIVE = "sys/module/d30_hwmon/version"
SRC = "usr/src/d30-hwmon-1.5.1"
TREE = "var/lib/dkms/d30-hwmon"
DISK = "lib/modules/test-pve/d30_hwmon.ko"
OLD = "lib/modules/other/d30_hwmon.ko"
OWNED = "d30_hwmon\n"


def put(path, contents=""):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(contents, encoding="utf8", newline="\n")


def get(path):
    return path.read_text() if path.is_file() else None


def fixture(root, version, scenario):
    for d in ("run", "sys/module", "var/lib/dkms", "usr/src", "etc/modules-load.d",
              "sys/class/hwmon/hwmon73", "lib/modules/test-pve/build"):
        (root / d).mkdir(parents=True)
    put(root / "lib/modules/test-pve/build/Makefile")
    if scenario != "headers":
        put(root / "lib/modules/test-pve/build/include/config/auto.conf")
        put(root / "lib/modules/test-pve/build/include/generated/utsrelease.h",
            '#define UTS_RELEASE "test-pve"\n')
    if scenario == "wrong_headers":
        put(root / "lib/modules/test-pve/build/include/generated/utsrelease.h",
            '#define UTS_RELEASE "other"\n')
    put(root / "trace")
    for f in INPUTS:
        shutil.copyfile(ROOT / f, root / f)
    for f in ("install.sh", "uninstall.sh", "lifecycle.sh"):
        script = get(ROOT / f)
        for prefix in ("/sys/", "/lib/modules/", "/usr/src", "/var/lib/dkms", "/etc/modules-load.d", "/etc/dkms/", "/run"):
            script = script.replace(prefix, "$sandbox" + prefix)
        # No fallback to real DKMS or module tools if a mock is missing.
        tools = "cat chmod cmp dirname find mkdir mktemp mv rm rmdir sha256sum sort touch"
        wrappers = "".join(f'{cmd}() {{ /usr/bin/{cmd} "$@"; }}\n' for cmd in tools.split())
        script = script.replace("export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C",
                                'export PATH=/nonexistent LC_ALL=C\n' + wrappers)
        script = script.replace('source "$DIR/lifecycle.sh"',
                                'sandbox=$PWD\nscenario=$1\nsource "$DIR/mock.sh"\nsource "$DIR/lifecycle.sh"')
        if f != "lifecycle.sh":
            assert 'source "$DIR/mock.sh"' in script and 'PATH=/nonexistent' in script
        put(root / f, script)
    shutil.copyfile(ROOT / "tests/mock.sh", root / "mock.sh")

    def installed(v, kernel):
        (root / "usr/src" / ("d30-hwmon-" + v)).mkdir(exist_ok=True)
        put(root / TREE / v / kernel / "x86_64/module/d30_hwmon.ko", v + "\n")
        put(root / TREE / v / kernel / "active")
        put(root / "lib/modules" / kernel / "d30_hwmon.ko", v + "\n")

    if version:
        installed(version, "test-pve")
        put(root / LIVE, version + "\n")
        put(root / BOOT, OWNED)
        hw = root / "sys/class/hwmon/hwmon73"
        put(hw / "name", OWNED)
        for kind, start, count in (("temp", 1, 7), ("fan", 1, 3), ("in", 0, 7)):
            for i in range(start, start + count):
                for field in ["label", "input"] + (["raw_low"] if kind == "temp" else []):
                    put(hw / f"{kind}{i}_{field}")
    if version == "1.5.1" or scenario in ("incomplete", "retry_build"):
        (root / TREE / "1.5.1").mkdir(parents=True, exist_ok=True)
        (root / SRC).mkdir(exist_ok=True)
        for f in INPUTS:
            shutil.copyfile(ROOT / f, root / SRC / f)
    if scenario in ("multiple", "other_active", "lost_history") or scenario.startswith("r01"):
        installed("1.5", "other")
    if scenario == "r01_preflight":
        (root / OLD).unlink()
    if scenario in ("same_other", "partial_remove"):
        installed("1.5.1", "other")
    if scenario in ("old_added", "old_built", "newer"):
        v = "1.6" if scenario == "newer" else "1.5"
        (root / "usr/src" / ("d30-hwmon-" + v)).mkdir()
        (root / TREE / v).mkdir()
        if scenario == "old_built":
            put(root / TREE / v / "test-pve/x86_64/module/d30_hwmon.ko", v + "\n")
    if scenario == "source_only":
        shutil.rmtree(root / TREE / "1.5.1")
        (root / DISK).unlink()
        shutil.rmtree((root / LIVE).parent)
    if scenario == "other_active":
        (root / TREE / "1.5.1/test-pve/active").unlink()
        installed("1.5", "test-pve")
        put(root / LIVE, "1.5\n")
    if scenario == "unsafe":
        (root / BOOT).unlink()
        (root / BOOT).mkdir()
    if scenario == "custom":
        put(root / BOOT, "# admin\n" + OWNED)
    if scenario == "overlap":
        (root / SRC).mkdir()
        for f in ("install.sh", "lifecycle.sh", "mock.sh", *INPUTS):
            shutil.copyfile(root / f, root / SRC / f)
    if scenario == "mismatch":
        put(root / LIVE, "1.4\n")
    if scenario == "unreadable":
        (root / LIVE).unlink()
    if scenario in ("unloaded", "load_unloaded", "auto_restore"):
        (root / LIVE).unlink()
        (root / LIVE).parent.rmdir()
    if scenario == "broken":
        put(root / SRC / "unexpected")
    if scenario in ("no_boot", "boot", "term_boot"):
        (root / BOOT).unlink()


def next_kernel_candidate(root):
    """DKMS 3.2.2 selection model for this project's numeric, enabled versions."""
    versions = (p.name for p in (root / TREE).glob("[0-9]*") if p.is_dir())
    return max(versions, key=lambda v: tuple(map(int, v.split("."))), default=None)


def case(spec):
    operation, initial, scenario, success = spec
    with tempfile.TemporaryDirectory(prefix="d30-") as t:
        root = Path(t)
        fixture(root, initial, scenario)
        script = root / (SRC if scenario == "overlap" else "") / (operation + ".sh")
        before = [get(root / f) for f in (DISK, LIVE, BOOT, OLD)]
        historical = root / TREE / "1.5"
        history = {p: p.read_bytes() for p in historical.rglob("*") if p.is_file()}
        for attempt in range(2 if scenario == "repeat" else 1):
            r = subprocess.run([BASH, "--noprofile", "--norc", str(script), scenario],
                               cwd=root, capture_output=True, text=True, timeout=60,
                               env={k: v for k, v in os.environ.items()
                                    if k not in ("BASH_ENV", "ENV") and not k.startswith("BASH_FUNC_")})
            out = r.stdout + r.stderr
            trace = get(root / "trace")
            disk, live, boot, other = after = [get(root / f) for f in (DISK, LIVE, BOOT, OLD)]
            try:
                assert (r.returncode == 0) == success
                assert r.returncode != 98
                assert "command not found" not in out
                if scenario in ("upgrade", "multiple", "boundary", "old_added", "old_built", "build",
                                "load", "install", "partial_add", "term_add", "cleanup", "retry_build"):
                    candidate = next_kernel_candidate(root)
                    if scenario in ("cleanup", "retry_build"):
                        assert candidate == "1.5.1" and "kernel updates" in out
                    elif success and operation == "install":
                        assert candidate == "1.5.1"
                    else:
                        expected = (initial or None) if operation == "install" else "1.5"
                        assert candidate == expected
                if scenario == "invalid_artifact":
                    assert "Candidate name" in out and "modprobe" not in trace
                if scenario == "r01_content":
                    assert other == before[3] + "\n"
                else:
                    assert other == (None if scenario in ("same_other", "lost_history", "partial_remove", "r01") else before[3])
                for p, data in history.items():
                    if p == historical / "other/active" and scenario in ("r01", "r01_marker"):
                        assert not p.exists()
                    elif p == historical / "test-pve/active" and (success or scenario in ("rollback_fail", "disk_only")) and operation == "install":
                        assert not p.exists()
                    else:
                        assert p.read_bytes() == data
                if scenario.startswith("term_"):
                    assert r.returncode == (23 if scenario == "term_rollback" else 130)
                if scenario in ("partial_add", "partial_uninstall"):
                    assert r.returncode == (17 if scenario == "partial_add" else 18)
                if operation == "install":
                    assert "--all" not in trace
                    if success:
                        assert after[:3] == ["1.5.1\n", "1.5.1\n", OWNED]
                        assert (root / TREE / "1.5.1/test-pve/active").is_file()
                        assert all(get(root / SRC / f) == get(ROOT / f) for f in INPUTS)
                        if initial == "1.5":
                            assert trace.index("dkms build") < trace.index("modprobe -r") < trace.index("dkms install")
                            assert (root / TREE / "1.5/test-pve").exists()
                        if scenario == "healthy":
                            assert "modprobe" not in trace and "dkms install" not in trace
                        if scenario == "sensors":
                            assert "display failed" in out
                    elif scenario.startswith("r01"):
                        assert after[:3] == before[:3] and "Installed and verified" not in out
                        assert "d30-hwmon/1.5 on other" in out
                        assert "-k other" not in trace and "depmod -a other" not in trace
                        if scenario == "r01_preflight":
                            assert "dkms add" not in trace and "modprobe" not in trace
                        else:
                            if scenario == "r01":
                                assert "dkms install -m d30-hwmon -v 1.5.1" not in trace
                            else:
                                assert "during other-kernel verification" in out
                            assert "Rollback verified for test-pve only" in out
                            assert "administrator action required" in out
                            assert (root / SRC).is_dir() and "dkms remove" not in trace
                    elif scenario in ("rollback_fail", "disk_only"):
                        assert "Rollback FAILED" in out and live is None and boot == before[2]
                        assert disk == ("1.5.1\n" if scenario == "disk_only" else None)
                        assert (root / SRC).is_dir() and (root / TREE / "1.5.1").exists()
                    else:
                        assert before == after
                        if scenario in ("install", "depmod", "load", "wrong", "missing", "boot",
                                        "load_unloaded", "file_version", "missing_device", "partial_uninstall",
                                        "term_install", "term_unload", "term_boot", "term_rollback", "false_uninstall",
                                        "auto_restore"):
                            assert "Rollback verified" in out
                            assert not (root / TREE / "1.5.1").exists()
                        else:
                            assert "dkms uninstall" not in trace
                        if scenario == "cleanup":
                            assert "cleanup incomplete" in out and (root / SRC).is_dir()
                        if scenario == "false_uninstall":
                            assert "dkms install -m d30-hwmon -v 1.5.1" not in trace
                        if scenario in ("build", "metadata", "busy", "partial_add", "term_add", "false_unload"):
                            assert not (root / TREE / "1.5.1").exists()
                        if scenario in ("early_dkms", "newer", "silent_status"):
                            assert "dkms add" not in trace and "modprobe" not in trace
                        if scenario in ("build", "staging", "headers", "wrong_headers", "add", "metadata",
                                        "nonroot", "unreadable", "bad_link", "malformed"):
                            assert "modprobe" not in trace
                elif success:
                    assert not (root / SRC).exists() and not (root / TREE / "1.5.1").exists()
                    if scenario == "other_active":
                        assert "modprobe" not in trace and before == after
                    else:
                        assert disk is None and live is None
                        assert boot == (before[2] if scenario in ("multiple", "custom") else None)
                else:
                    assert (root / SRC).exists() and boot == before[2]
                    assert "Verified removal" not in out
                    if scenario in ("busy", "unsafe", "broken", "source_only", "false_unload"):
                        assert before == after and "dkms remove" not in trace
                    if scenario in ("remove", "false_remove", "partial_remove"):
                        assert disk == before[0] and live is None and (root / TREE / "1.5.1").exists()
                    if scenario in ("depmod", "lost_history"):
                        assert disk is None and live is None
                    if scenario == "orphan":
                        assert disk == before[0] and live is None
            except AssertionError as exc:
                raise AssertionError((spec, before, after, out, trace)) from exc
    return "PASS " + " ".join((operation, initial or "fresh", scenario))


if __name__ == "__main__":
    specs = [("install", "1.5", s, False) for s in (
        "nonroot headers locked status staging add build install depmod load wrong missing "
        "busy cleanup metadata mismatch unsafe overlap custom rollback_fail wrong_headers "
        "unreadable bad_link malformed load_unloaded file_version missing_device "
        "early_dkms newer invalid_artifact silent_status partial_add partial_uninstall "
        "false_unload false_uninstall disk_only term_add term_unload term_install term_boot term_rollback "
        "retry_build auto_restore r01 r01_marker r01_preflight r01_content").split()]
    specs += [("install", "", "load", False), ("install", "1.5", "boot", False),
              ("install", "1.5.1", "broken", False)]
    specs += [("install", v, s, True) for v, s in (
        ("", "clean"), ("", "optional"), ("", "sensors"), ("1.5", "upgrade"),
        ("1.5", "multiple"), ("1.5", "incomplete"), ("1.5.1", "healthy"),
        ("1.5.1", "unloaded"), ("1.5.1", "no_boot"), ("1.5", "boundary"))]
    specs += [("uninstall", "1.5.1", s, False) for s in
              "busy remove false_remove depmod unsafe broken partial_remove lost_history orphan source_only false_unload".split()]
    specs += [("uninstall", "1.5.1", s, True) for s in
              "normal repeat multiple custom other_active same_other old_added old_built".split()]
    specs.append(("uninstall", "", "absent", True))
    with ThreadPoolExecutor(max_workers=4) as pool:
        for result in pool.map(case, specs):
            print(result, flush=True)
    print(len(specs), "lifecycle cases passed")
