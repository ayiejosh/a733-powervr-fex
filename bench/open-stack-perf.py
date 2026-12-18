#!/usr/bin/env python3
"""Repeatable A733 open-stack CPU/GPU/FEX benchmark with medians and environment facts.

Quiesce CRD capture/CRD hosts and the browser before running for low-variance numbers.
"""
import argparse
import glob
import json
import os
import re
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
BACKEND = "/opt/mesa-native/lib/aarch64-linux-gnu"
DRIVER = "/opt/mesa-native/lib/aarch64-linux-gnu/dri"
ICD = "/usr/share/vulkan/icd.d/zz-powervr-open.json"
ROOTFS = "/home/radxa/crd-rootfs"


def run(cmd, env=None, timeout=240, input_text=None):
    """Run a command and return (rc, combined output)."""
    try:
        p = subprocess.run(cmd, env=env, input=input_text, capture_output=True, text=True, timeout=timeout)
        return p.returncode, p.stdout + p.stderr
    except subprocess.TimeoutExpired as e:
        return 124, (e.stdout or "") + (e.stderr or "")
    except FileNotFoundError:
        return 127, f"missing: {cmd[0]}"


def one(pattern, text):
    """Return the first float captured by pattern."""
    m = re.search(pattern, text, re.M)
    return float(m.group(1)) if m else None


def stats(values):
    values = [v for v in values if v is not None]
    if not values:
        return None
    return {"values": values, "median": statistics.median(values), "min": min(values), "max": max(values)}


def native_env():
    """Environment matching startplasma-native (Mesa 26.3 in /opt/mesa-native)."""
    env = os.environ.copy()
    env.update({
        "LD_LIBRARY_PATH": BACKEND + ":" + env.get("LD_LIBRARY_PATH", ""),
        "LIBGL_DRIVERS_PATH": DRIVER,
        "VK_ICD_FILENAMES": ICD,
        "VK_DRIVER_FILES": ICD,
        "PVR_I_WANT_A_BROKEN_VULKAN_DRIVER": "1",
        "XDG_RUNTIME_DIR": "/run/user/1000",
        "DBUS_SESSION_BUS_ADDRESS": "unix:path=/run/user/1000/bus",
    })
    return env


def xauth():
    """Read the auth file of this session's rootless Xwayland :0."""
    pids = subprocess.run(["pgrep", "-f", "^/usr/bin/Xwayland :0 "], capture_output=True, text=True).stdout.split()
    for pid in pids:
        try:
            raw = Path(f"/proc/{pid}/environ").read_bytes().decode(errors="ignore")
            for item in raw.split("\0"):
                if item.startswith("XAUTHORITY="):
                    return item.split("=", 1)[1]
        except OSError:
            pass
    return os.environ.get("XAUTHORITY", "")


def read_version():
    """Capture the active kernel, driver, Mesa, FEX and clock facts."""
    info = {
        "uname": os.uname().release,
        "boot_mode": None,
        "driver": None,
        "cmdline": re.sub(r"root=UUID=\S+", "root=UUID=REDACTED", re.sub(r"(mac1?_addr)=\S+", r"\1=REDACTED", Path("/proc/cmdline").read_text().strip())),
    }
    for path, key in (("/var/lib/open-stack-health/boot-mode", "boot_mode"),):
        try:
            info[key] = Path(path).read_text().strip()
        except OSError:
            pass
    try:
        info["driver"] = os.path.basename(os.readlink("/sys/bus/platform/devices/1800000.gpu/driver"))
    except OSError:
        pass
    cpu_clk = {}
    for c in (0, 6, 7):
        p = Path(f"/sys/devices/system/cpu/cpu{c}/cpufreq/scaling_cur_freq")
        if p.exists():
            cpu_clk[f"cpu{c}_khz"] = int(p.read_text())
    info["cpu_clk"] = cpu_clk
    temps = {}
    for z in sorted(glob.glob("/sys/class/thermal/thermal_zone*/temp")):
        name = Path(z).parent.joinpath("type").read_text().strip()
        temps[name] = int(Path(z).read_text()) / 1000.0
    info["temps_c"] = temps
    try:
        raw = Path("/proc/sys/fs/binfmt_misc/FEX-x86_64").read_text()
        m = re.search(r"^interpreter (.*)$", raw, re.M)
        info["binfmt_fex"] = m.group(1) if m else None
    except OSError:
        pass
    env = native_env()
    env["DISPLAY"] = ":0"
    env["XAUTHORITY"] = xauth()
    _, out = run(["glxinfo", "-B"], env=env, timeout=20)
    info["gl_renderer"] = next((l.split(": ", 1)[1] for l in out.splitlines() if "OpenGL renderer string:" in l), None)
    info["gl_version"] = next((l.split(": ", 1)[1] for l in out.splitlines() if "OpenGL core profile version string:" in l), None)
    _, out = run(["vulkaninfo", "--summary"], env=env, timeout=20)
    info["vk_driver"] = next((l.split("=", 1)[1].strip() for l in out.splitlines() if "driverInfo" in l), None)
    info["vk_device"] = next((l.split("=", 1)[1].strip() for l in out.splitlines() if "deviceName" in l), None)
    _, out = run(["sysbench", "--version"], env=env, timeout=10)
    info["sysbench"] = out.strip().splitlines()[0] if out.strip() else None
    info["loadavg"] = Path("/proc/loadavg").read_text().strip()
    return info


def build_tools(tmpdir):
    """Compile native and x86 helper benchmarks once."""
    tools = {}
    glbench = Path(tmpdir) / "glbench"
    rc, out = run(["gcc", "-O2", str(HERE / "glbench.c"), "-o", str(glbench),
                   "-lEGL", "-lGLESv2", "-lgbm", "-ldl"], timeout=60)
    if rc == 0:
        tools["glbench"] = str(glbench)
    for name, src, extra in (
        ("uatomic_x86", "uatomic.c", []),
        ("tcreate_x86", "tcreate.c", ["-pthread"]),
        ("x87l_x86", "x87l.c", []),
    ):
        outbin = Path(tmpdir) / name
        rc, out = run(["x86_64-linux-gnu-gcc", "-O2", "-static"] + extra + [str(HERE / src), "-o", str(outbin)], timeout=60)
        if rc == 0:
            tools[name] = str(outbin)
    return tools


def measure_cpu(reps, env):
    """Measure sysbench one-thread on a big core and all-core."""
    out = {}
    for key, cores, threads, seconds in (("cpu.1thread.big", "6", 1, 5), ("cpu.8thread", None, 8, 8)):
        cmd = ["sysbench", "cpu", "--cpu-max-prime=20000", f"--threads={threads}", f"--time={seconds}", "run"]
        if cores:
            cmd = ["taskset", "-c", cores] + cmd
        vals = []
        for _ in range(reps):
            _, txt = run(cmd, env=env, timeout=60)
            vals.append(one(r"events per second:\s*([0-9.]+)", txt))
        out[key] = stats(vals)
    return out


def measure_gpu(reps, glmark_reps, env, tools):
    """Measure offscreen GLES, Vulkan, Wayland GL, and X11 swap throughput."""
    out = {}
    if "glbench" in tools:
        for loop, frames in ((4, 300), (16, 300), (64, 200), (256, 60)):
            vals = []
            for _ in range(reps):
                _, txt = run([tools["glbench"], "none", str(loop), str(frames)], env=env, timeout=90)
                vals.append(one(r"-> [0-9.]+ fps, ([0-9.]+) Mpix/s", txt))
            out[f"gpu.glbench.loop{loop}.Mpix"] = stats(vals)
    xa = xauth()
    xenv = env.copy()
    xenv.update({"DISPLAY": ":0", "XAUTHORITY": xa})
    vals = []
    for _ in range(reps):
        _, txt = run(["vkmark", "-b", ":duration=2", "--winsys", "xcb"], env=xenv, timeout=180)
        vals.append(one(r"vkmark Score:\s*([0-9]+)", txt))
    out["gpu.vkmark.score"] = stats(vals)
    wenv = env.copy()
    wenv.pop("DISPLAY", None)
    wenv.update({"WAYLAND_DISPLAY": "wayland-0"})
    vals = []
    for _ in range(glmark_reps):
        _, txt = run(["glmark2-wayland", "-b", ":duration=2"], env=wenv, timeout=240)
        vals.append(one(r"glmark2 Score:\s*([0-9]+)", txt))
    out["gpu.glmark2_wayland.score"] = stats(vals)
    for label, vsync in (("on", None), ("off", "0")):
        vals = []
        for _ in range(reps):
            e = xenv.copy()
            if vsync is not None:
                e["vblank_mode"] = vsync
            _, txt = run(["/usr/local/bin/x11-swap-bench", ":0", "800", "600", "2", "0"], env=e, timeout=30)
            vals.append(one(r"= ([0-9.]+) fps", txt))
        out[f"gpu.x11_swap.vsync_{label}.fps"] = stats(vals)
    return out


def fex_openssl(env, bin_path):
    """Run OpenSSL SHA-256 8192-byte speed under a FEX interpreter."""
    e = env.copy()
    e["FEX_ROOTFS"] = ROOTFS
    cmd = ["taskset", "-c", "6", bin_path, f"{ROOTFS}/usr/bin/openssl", "speed", "-evp", "sha256", "-seconds", "1"]
    _, txt = run(cmd, env=e, timeout=90)
    return one(r"^sha256\s+[0-9.]+k\s+[0-9.]+k\s+[0-9.]+k\s+[0-9.]+k\s+([0-9.]+)k", txt)


def measure_fex(reps, env, tools, paths):
    """Measure FEX atomic/thread/x87/OpenSSL metrics for each named path."""
    out = {}
    x87_home = tempfile.mkdtemp(prefix="fex-x87-")
    for name, bin_path in paths.items():
        if not os.access(bin_path, os.X_OK):
            continue
        prefix = f"fex.{name}"
        vals = []
        for _ in range(reps):
            v = fex_openssl(env, bin_path)
            vals.append(v / 1024 if v is not None else None)
        out[f"{prefix}.sha256_8192.MBps"] = stats(vals)
        for off, key in (("0", "aligned"), ("2", "unaligned"), ("14", "split")):
            vals = []
            for _ in range(reps):
                _, txt = run(["taskset", "-c", "6", bin_path, tools["uatomic_x86"], "30000000", off], env=env, timeout=120)
                vals.append(one(r"([0-9.]+) Mops/s", txt))
            out[f"{prefix}.atomic.{key}.Mops"] = stats(vals)
        vals = []
        for _ in range(reps):
            _, txt = run(["taskset", "-c", "6", bin_path, tools["tcreate_x86"], "10000"], env=env, timeout=90)
            vals.append(one(r"([0-9.]+) ns/op", txt))
        out[f"{prefix}.tcreate.nsop"] = stats(vals)
        for rp in ("0", "1"):
            home = Path(x87_home) / f"rp{rp}"
            (home / ".fex-emu").mkdir(parents=True, exist_ok=True)
            (home / ".fex-emu" / "Config.json").write_text('{"Config":{"X87ReducedPrecision":"%s"}}' % rp)
            e = env.copy()
            e["HOME"] = str(home)
            vals = []
            for _ in range(reps):
                _, txt = run(["taskset", "-c", "6", bin_path, tools["x87l_x86"], "20000000"], env=e, timeout=90)
                vals.append(one(r"([0-9.]+) ns/iter", txt))
            out[f"{prefix}.x87.RP{rp}.nsiter"] = stats(vals)
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--reps", type=int, default=3)
    ap.add_argument("--glmark-reps", type=int, default=1)
    ap.add_argument("--out", default="")
    ap.add_argument("--skip-cpu", action="store_true")
    ap.add_argument("--skip-gpu", action="store_true")
    ap.add_argument("--skip-fex", action="store_true")
    ap.add_argument("--fex", action="append", default=[], help="label=path; repeatable")
    args = ap.parse_args()

    env = native_env()
    info = read_version()
    print("environment:", json.dumps(info, indent=2))
    result = {"timestamp": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "info": info, "metrics": {}}
    with tempfile.TemporaryDirectory(prefix="a733-perf-") as tmp:
        tools = build_tools(tmp)
        if not args.skip_cpu:
            result["metrics"].update(measure_cpu(args.reps, env))
        if not args.skip_gpu:
            result["metrics"].update(measure_gpu(args.reps, args.glmark_reps, env, tools))
        if not args.skip_fex:
            paths = {}
            for item in args.fex:
                if "=" in item:
                    k, v = item.split("=", 1)
                    paths[k] = v
            if not paths:
                paths = {
                    "hybrid": "/opt/fex-test/bin/FEXInterpreter",
                    "old": "/opt/fex/bin/FEXInterpreter",
                }
            for k in ("uatomic_x86", "tcreate_x86", "x87l_x86"):
                if k not in tools:
                    print(f"warning: {k} not built", file=sys.stderr)
            result["metrics"].update(measure_fex(args.reps, env, tools, paths))
    for key, val in result["metrics"].items():
        if val is None:
            print(f"{key}: NA")
        else:
            print(f"{key}: median={val['median']:.3g} min={val['min']:.3g} max={val['max']:.3g} n={len(val['values'])}")
    if args.out:
        Path(args.out).write_text(json.dumps(result, indent=2) + "\n")
        print("wrote", args.out)


if __name__ == "__main__":
    main()
