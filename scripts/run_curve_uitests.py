#!/usr/bin/env python3
import json
import shutil
import subprocess
from pathlib import Path

LOG_DIR = Path("build/curve-uitest-shots")
LOG_DIR.mkdir(parents=True, exist_ok=True)
LOG_PATH = LOG_DIR / "curve-uitest.log"
LOG_PATH.write_text("", encoding="utf-8")


def run(args, timeout=120):
    p = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
    return p.returncode, p.stdout, p.stderr


def log(msg):
    print(msg, flush=True)
    with LOG_PATH.open("a", encoding="utf-8") as f:
        f.write(str(msg) + "\n")


def main():
    rc, out, _ = run(["xcrun", "simctl", "list", "runtimes", "-j"])
    rts = [r for r in json.loads(out).get("runtimes", []) if "iOS" in r.get("name", "") and r.get("isAvailable", True)]
    _, sdkver_out, _ = run(["xcodebuild", "-sdk", "iphonesimulator", "-version"])
    sdk_ver = ""
    for ln in sdkver_out.splitlines():
        if ln.strip().startswith("ProductVersion:"):
            sdk_ver = ln.split(":", 1)[1].strip()
    def _ver_tuple(v):
        try:
            return tuple(int(x) for x in v.split("."))
        except Exception:
            return (0,)
    rts.sort(key=lambda r: (0 if r.get("version") == sdk_ver else 1, tuple(-x for x in _ver_tuple(r.get("version", "0")))))
    log(f"SDK iphonesimulator ProductVersion={sdk_ver}; runtimes={[ (r.get('name'), r.get('version')) for r in rts ]}")

    _, out, _ = run(["xcrun", "simctl", "list", "devicetypes", "-j"])
    all_dts = [d["name"] for d in json.loads(out).get("devicetypes", [])]
    cand_names_main = sorted([n for n in all_dts if "iPhone" in n and "Pro Max" in n], reverse=True)
    cand_others = sorted([n for n in all_dts if "iPhone" in n and "Pro Max" not in n], reverse=True)
    cand_names = cand_names_main + cand_others

    udid = ""
    for rt in rts:
        sdt = [x["name"] for x in rt.get("supportedDeviceTypes", [])]
        tried = [n for n in cand_names if not sdt or n in sdt]
        for name in tried[:5]:
            rc, out, err = run(["xcrun", "simctl", "create", "ci-uitest-iphone", name, rt["identifier"]])
            if rc == 0 and out.strip():
                udid = out.strip()
                log(f"Created simulator {name} -> {udid}")
                break
        if udid:
            break

    if not udid:
        log("Failed to create simulator")
        return

    run(["xcrun", "simctl", "boot", udid])
    run(["xcrun", "simctl", "bootstatus", udid, "-b"], timeout=180)

    cmd = [
        "xcodebuild", "test",
        "-project", "OpenDATA.xcodeproj",
        "-scheme", "OpenDATA",
        "-configuration", "Debug",
        "-destination", f"platform=iOS Simulator,id={udid}",
        "CODE_SIGNING_ALLOWED=NO",
        "CODE_SIGNING_REQUIRED=NO",
        "-derivedDataPath", "build/DuoSimDD",
        "-only-testing:OpenDATAUITests/CurveLibraryTapUITests",
        "-test-timeouts-enabled", "YES",
        "-default-test-execution-time-allowance", "60",
        "-resultBundlePath", "build/CurveUITest.xcresult",
        "test",
    ]
    import threading
    stop_snap = threading.Event()
    def _snap_loop(u):
        idx = 0
        while not stop_snap.is_set():
            idx += 1
            dst_png = LOG_DIR / f"screen_{idx:03d}.png"
            try:
                subprocess.run(["xcrun", "simctl", "io", u, "screenshot", str(dst_png)], capture_output=True, timeout=20)
            except Exception:
                pass
            stop_snap.wait(5.0)
    snap_thread = threading.Thread(target=_snap_loop, args=(udid,), daemon=True)
    snap_thread.start()
    log("Started simctl background screenshot loop")
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1)
    def _reader(stream, lf):
        try:
            for line in stream:
                lf.write(line)
                lf.flush()
                if "UITEST_" in line or "Test Case" in line or "Test Suite" in line or "error:" in line or "timed out" in line.lower():
                    print(line.rstrip(), flush=True)
        except Exception as ex:
            print("reader exc:", ex, flush=True)
        finally:
            lf.close()
    th = threading.Thread(target=_reader, args=(proc.stdout, LOG_PATH.open("a", encoding="utf-8")), daemon=True)
    th.start()
    killed = False
    try:
        rc = proc.wait(timeout=360)
    except subprocess.TimeoutExpired:
        killed = True
        log("WATCHDOG_TIMEOUT_KILL: xcodebuild exceeded 360s, killing now")
        proc.kill()
        try:
            proc.wait(timeout=15)
        except Exception:
            pass
        rc = -9
    th.join(timeout=10)
    stop_snap.set()
    snap_thread.join(timeout=25)
    log(f"xcodebuild test exit code: {rc} killed_by_watchdog={killed}")
    run(["xcrun", "simctl", "io", udid, "screenshot", str(LOG_DIR / "screen_final.png")], timeout=20)
    log("Saved final screen shot")

    raw_dir = Path("build/curve_uitest_raw_shots")
    if raw_dir.exists():
        shutil.rmtree(raw_dir)
    rc_exp, out_exp, err_exp = run([
        "xcrun", "xcresulttool", "export", "attachments",
        "--path", "build/CurveUITest.xcresult",
        "--output-path", str(raw_dir),
    ], timeout=120)
    log(f"xcresulttool export attachments rc={rc_exp} out={out_exp[:300]} err={err_exp[:300]}")

    if raw_dir.is_dir():
        pngs = sorted([p for p in raw_dir.rglob("*") if p.suffix.lower() == ".png"])
        for idx, src in enumerate(pngs, 1):
            dst = LOG_DIR / f"attachment_{idx:02d}_{src.name[:8]}.png"
            shutil.copy2(src, dst)
        log(f"Copied {len(pngs)} screenshot attachments to {LOG_DIR}")

    log(f"UITEST_SUITE_PASSED={rc == 0}")
    run(["xcrun", "simctl", "shutdown", udid], timeout=30)


if __name__ == "__main__":
    try:
        main()
    except Exception as e:
        log(f"script exception: {e}")
