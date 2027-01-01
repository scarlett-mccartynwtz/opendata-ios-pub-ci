#!/usr/bin/env python3
import json
import shutil
import subprocess
import threading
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
    log(f"SDK iphonesimulator ProductVersion={sdk_ver}; runtimes={[(r.get('name'), r.get('version')) for r in rts]}")

    _, out, _ = run(["xcrun", "simctl", "list", "devicetypes", "-j"])
    all_dts = [d["name"] for d in json.loads(out).get("devicetypes", [])]
    # Prefer Duo device type so we test Duo layout too, fallback to standard iPhone
    duo_first = sorted([n for n in all_dts if "Duo" in n], reverse=True)
    pro_max = sorted([n for n in all_dts if "iPhone" in n and "Pro Max" in n], reverse=True)
    others = sorted([n for n in all_dts if "iPhone" in n and "Pro Max" not in n and "Duo" not in n], reverse=True)
    cand_names = duo_first + pro_max + others

    udid = ""
    for rt in rts:
        sdt = [x["name"] for x in rt.get("supportedDeviceTypes", [])]
        tried = [n for n in cand_names if not sdt or n in sdt]
        for name in tried:
            rc, out, err = run(["xcrun", "simctl", "create", "ci-uitest-device", name, rt["identifier"]])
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
    run(["xcrun", "simctl", "bootstatus", udid, "-b"], timeout=240)

    common = [
        "-project", "OpenDATA.xcodeproj",
        "-scheme", "OpenDATA",
        "-configuration", "Debug",
        "-destination", f"platform=iOS Simulator,id={udid}",
        "CODE_SIGNING_ALLOWED=NO",
        "CODE_SIGNING_REQUIRED=NO",
        "-derivedDataPath", "build/DuoSimDD",
    ]

    # 1) Build for testing first (separate from test budget)
    bf_cmd = ["xcodebuild", "build-for-testing"] + common
    log("Running build-for-testing: " + " ".join(bf_cmd))
    try:
        rc_bf, out_bf, _ = run(bf_cmd, timeout=900)
    except subprocess.TimeoutExpired:
        rc_bf = -1
        out_bf = "build-for-testing timed out after 900s"
    (LOG_DIR / "build-for-testing.log").write_text(out_bf, encoding="utf-8")
    log(f"build-for-testing exit code: {rc_bf}")
    if rc_bf != 0:
        for ln in out_bf.splitlines():
            if "error:" in ln:
                log("BF_ERR: " + ln[:250])

    # 2) Start simctl screenshot loop AFTER build, compressed with sips so zip stays small
    stop_snap = threading.Event()

    def _snap_loop(u):
        tmp_dir = LOG_DIR / "_raw_caps"
        tmp_dir.mkdir(exist_ok=True)
        idx = 0
        while not stop_snap.is_set():
            idx += 1
            raw_p = tmp_dir / f"cap_{idx:03d}.png"
            try:
                subprocess.run(["xcrun", "simctl", "io", u, "screenshot", str(raw_p)], capture_output=True, timeout=15)
                if raw_p.exists():
                    jpg_p = LOG_DIR / f"screen_{idx:03d}.jpg"
                    subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "72", "-Z", "1100", str(raw_p), "--out", str(jpg_p)], capture_output=True, timeout=10)
                    raw_p.unlink(missing_ok=True)
            except Exception:
                pass
            stop_snap.wait(4.0)

    snap_thread = threading.Thread(target=_snap_loop, args=(udid,), daemon=True)
    snap_thread.start()
    log("Started compressed simctl background screenshot loop")

    methods = ["testA_DetailOpensAndShareCardClean", "testB_StageCardOpensQuickEdit"]
    overall_ok = True
    for m_name in methods:
        res_path = f"build/UITest_{m_name}.xcresult"
        t_cmd = [
            "xcodebuild", "test-without-building",
        ] + common + [
            f"-only-testing:OpenDATAUITests/CurveLibraryTapUITests/{m_name}",
            "-resultBundlePath", res_path,
            "-test-timeouts-enabled", "YES",
            "-default-test-execution-time-allowance", "45",
        ]
        log(f"Running test-without-building {m_name}")
        proc = subprocess.Popen(t_cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        tlog_path = LOG_DIR / f"test_{m_name}.log"
        killed = False
        try:
            out_t, _ = proc.communicate(timeout=105)
            rc_t = proc.returncode
        except subprocess.TimeoutExpired:
            killed = True
            proc.kill()
            try:
                out_t, _ = proc.communicate(timeout=10)
            except Exception:
                out_t = ""
            rc_t = -9
        tlog_path.write_text(out_t or "", encoding="utf-8")
        for ln in (out_t or "").splitlines():
            if any(k in ln for k in ["UITEST_", "Test Case", "Test Suite", "Executed ", "failed", "passed", "error:"]):
                log(f"[{m_name}] {ln[:230]}")
        log(f"{m_name} finished rc={rc_t} killed={killed}")

        # Export attachments from this isolated xcresult if Info.plist exists
        if Path(res_path, "Info.plist").exists():
            raw_dir = Path(f"build/raw_att_{m_name}")
            if raw_dir.exists():
                shutil.rmtree(raw_dir)
            rc_exp, out_exp, err_exp = run(["xcrun", "xcresulttool", "export", "attachments", "--path", res_path, "--output-path", str(raw_dir)], timeout=60)
            log(f"{m_name} export attachments rc={rc_exp}")
            if raw_dir.is_dir():
                for idx, png in enumerate(sorted(raw_dir.rglob("*.png")), 1):
                    dst = LOG_DIR / f"xc_{m_name[:5]}_{idx:02d}.jpg"
                    subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "80", "-Z", "1400", str(png), "--out", str(dst)], capture_output=True, timeout=10)
        else:
            log(f"{m_name} xcresult Info.plist missing (killed early), relying on simctl screen_*.jpg")

        if rc_t != 0:
            overall_ok = False

    stop_snap.set()
    snap_thread.join(timeout=20)
    subprocess.run(["xcrun", "simctl", "shutdown", udid], capture_output=True, timeout=20)
    log(f"UITEST_SUITE_PASSED={overall_ok}")


if __name__ == "__main__":
    try:
        main()
    except Exception as e:
        log(f"script exception: {e}")
