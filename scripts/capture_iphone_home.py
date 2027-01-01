#!/usr/bin/env python3
import json
import os
import subprocess
import time
from pathlib import Path

OUT_DIR = Path("build/iphone-home-shots")
OUT_DIR.mkdir(parents=True, exist_ok=True)
LOG_PATH = OUT_DIR / "iphone_log.txt"
APP_SIM = Path("build/DuoSimDD/Build/Products/Debug-iphonesimulator/OpenDATA.app")


def run_cmd(args, timeout=120):
    p = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
    return p.returncode, p.stdout, p.stderr


def log(msg):
    print(msg, flush=True)
    with LOG_PATH.open("a") as f:
        f.write(str(msg) + "\n")


def main():
    LOG_PATH.write_text("=== iPhone Pro Max home capture ===\n")
    if not APP_SIM.is_dir():
        log(f"Simulator app missing: {APP_SIM}")
        return

    _, out, _ = run_cmd(["xcrun", "simctl", "list", "runtimes", "-j"])
    rts = [r for r in json.loads(out).get("runtimes", []) if "iOS" in r.get("name", "") and r.get("isAvailable", True)]
    rts.sort(key=lambda r: (0 if r.get("identifier", "").endswith("iOS-27-1") else 1, r.get("version", "")), reverse=False)

    _, out, _ = run_cmd(["xcrun", "simctl", "list", "devicetypes", "-j"])
    all_dts = [d["name"] for d in json.loads(out).get("devicetypes", [])]
    cand_names = [n for n in all_dts if "iPhone" in n and "Pro Max" in n]
    cand_names.sort(reverse=True)

    udid = ""
    for rt in rts:
        sdt = [x["name"] for x in rt.get("supportedDeviceTypes", [])]
        tried = [n for n in cand_names if (not sdt or n in sdt)]
        log(f"Trying runtime {rt['identifier']} with candidates {tried[:5]}")
        for name in tried[:5]:
            rc, out, err = run_cmd(["xcrun", "simctl", "create", "ci-iphone-promax", name, rt["identifier"]])
            if rc == 0 and out.strip():
                udid = out.strip()
                log(f"Created device {name} -> UDID {udid}")
                break
            log(f"create failed for {name}: {err.strip()[:200]}")
        if udid:
            break

    if not udid:
        log("No simulator device could be created")
        return

    run_cmd(["xcrun", "simctl", "boot", udid])
    run_cmd(["xcrun", "simctl", "bootstatus", udid, "-b"], timeout=180)
    run_cmd(["xcrun", "simctl", "install", udid, str(APP_SIM)])
    run_cmd(["xcrun", "simctl", "launch", udid, "io.opendata.mobile", "-DuoDemo"])
    time.sleep(10)
    shot = OUT_DIR / "iphone_promax_home.png"
    rc, out, err = run_cmd(["xcrun", "simctl", "io", udid, "screenshot", str(shot)])
    log(f"home screenshot rc={rc} exists={shot.exists()}")

    # 第二张：曲线库页「扫码导入」按钮与下拉筛选菜单
    run_cmd(["xcrun", "simctl", "terminate", udid, "io.opendata.mobile"], timeout=20)
    time.sleep(1.5)
    run_cmd(["xcrun", "simctl", "launch", udid, "io.opendata.mobile", "-DuoDemo", "-DuoDemoCurves"])
    time.sleep(9)
    shot2 = OUT_DIR / "iphone_curves_qr_entry.png"
    rc2, _, err2 = run_cmd(["xcrun", "simctl", "io", udid, "screenshot", str(shot2)])
    log(f"curves screenshot rc={rc2} err={err2.strip()} exists={shot2.exists()}")

    # 第三张：二维码分享卡片弹窗（验证二维码真实渲染清晰可扫）
    run_cmd(["xcrun", "simctl", "terminate", udid, "io.opendata.mobile"], timeout=20)
    time.sleep(1.5)
    run_cmd(["xcrun", "simctl", "launch", udid, "io.opendata.mobile", "-DuoDemo", "-DuoDemoCurves", "-DuoDemoQRShare"])
    time.sleep(11)
    shot3 = OUT_DIR / "iphone_qr_share_card.png"
    rc3, _, err3 = run_cmd(["xcrun", "simctl", "io", udid, "screenshot", str(shot3)])
    log(f"qr card screenshot rc={rc3} err={err3.strip()} exists={shot3.exists()}")

    run_cmd(["xcrun", "simctl", "shutdown", udid])


if __name__ == "__main__":
    try:
        main()
    except Exception as e:
        log(f"exception: {e}")
