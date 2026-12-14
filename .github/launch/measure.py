#!/usr/bin/env python3
"""Launch timing for the Release builds, on a fresh Simulator (see launch-profile.yml).

For each app: how long the screen stays on the plain launch color after a tap on the icon,
the first launch after install and launches after it, read from screenshots; then a Time
Profiler trace of a first launch, and what the main thread was doing while nothing showed.

Usage: measure.py <products dir>   (Release-iphonesimulator, with Capiche.app and Undersong.app)
"""
import json
import warnings
warnings.simplefilter("ignore", DeprecationWarning)
import os
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
from collections import Counter, defaultdict

from PIL import Image

PRODUCTS = sys.argv[1]
APPS = [("Capiche", "com.capiche.app"), ("Undersong", "com.undersong.app")]
# LaunchBackground in both apps' asset catalogs (0.07, 0.06, 0.16).
LAUNCH = (18, 15, 41)
OUT = os.environ.get("LAUNCH_OUT", "launch-out")
os.makedirs(OUT, exist_ok=True)


def run(*args, check=True, timeout=300):
    return subprocess.run(args, check=check, capture_output=True, text=True, timeout=timeout)


def pick_device():
    devices = json.loads(run("xcrun", "simctl", "list", "devices", "available", "-j").stdout)["devices"]
    best = None
    for runtime, list_ in devices.items():
        if "iOS" not in runtime:
            continue
        for d in list_:
            if d["name"] in ("iPhone 16", "iPhone 16 Pro", "iPhone 15") and (best is None or runtime > best[0]):
                best = (runtime, d["udid"], d["name"])
    if not best:
        raise SystemExit("no iPhone simulator")
    print(f"device: {best[2]} on {best[0].split('.')[-1]} ({best[1]})", flush=True)
    return best[1]


def shows_launch_color(path):
    """Whether the screen (below the status bar) is still the plain launch color."""
    img = Image.open(path).convert("RGB")
    w, h = img.size
    img = img.crop((0, int(h * 0.08), w, h)).resize((90, 180))
    px = list(img.getdata())
    off = sum(1 for p in px if max(abs(p[i] - LAUNCH[i]) for i in range(3)) > 14)
    return off / len(px) < 0.01


def thumbnail(path, width=150):
    """A small JPEG of the screen, in the log as base64 (the run's artifacts can't be read
    from everywhere its log can)."""
    import base64
    import io
    img = Image.open(path).convert("RGB")
    img = img.resize((width, int(img.size[1] * width / img.size[0])))
    buf = io.BytesIO()
    img.save(buf, "JPEG", quality=55)
    return base64.b64encode(buf.getvalue()).decode()


def time_to_content(udid, bundle, label, limit=25.0):
    """Seconds from launch until the screen shows anything but the launch color, with what
    the app printed meanwhile (host time of each line)."""
    import threading
    shot = os.path.join(OUT, "shot.png")
    t0 = time.monotonic()
    proc = subprocess.Popen(["xcrun", "simctl", "launch", "--console-pty", udid, bundle],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
    lines = []

    def read():
        for line in proc.stdout:
            lines.append((time.monotonic() - t0, line.rstrip()))

    threading.Thread(target=read, daemon=True).start()
    first = None
    seen = []
    while time.monotonic() - t0 < limit:
        taken = time.monotonic() - t0
        r = run("xcrun", "simctl", "io", udid, "screenshot", "--type=png", shot, check=False)
        if r.returncode != 0:
            continue
        plain = shows_launch_color(shot)
        seen.append((round(taken, 2), plain))
        if not plain:
            first = taken
            break
    if first is not None:
        print(f"    THUMB {label}-first {thumbnail(shot)}")
        time.sleep(3)
        run("xcrun", "simctl", "io", udid, "screenshot", "--type=png", shot)
        print(f"    THUMB {label}-3s-later {thumbnail(shot)}")
    else:
        time.sleep(1)
    shown = f"{first:.2f} s" if first is not None else f"over {limit:.0f} s"
    print(f"  {label}: launch color for {shown} (screenshots at {seen[:12]})", flush=True)
    for t, line in lines[:40]:
        print(f"    {t:6.2f}s {line[:200]}")
    proc.terminate()
    return first


def terminate(udid, bundle):
    run("xcrun", "simctl", "terminate", udid, bundle, check=False)
    time.sleep(2)


def reinstall(udid, app, bundle):
    run("xcrun", "simctl", "uninstall", udid, bundle, check=False)
    run("xcrun", "simctl", "install", udid, app)
    time.sleep(3)


# MARK: - Time Profiler

def trace_first_launch(udid, app, bundle, name):
    """A Time Profiler trace of the whole Mac while the app launches fresh: a Simulator app
    is a Mac process, so its samples are in it, symbolized from the build."""
    reinstall(udid, app, bundle)
    trace = os.path.join(OUT, f"{name}-first-launch.trace")
    rec = subprocess.Popen(["sudo", "xcrun", "xctrace", "record", "--template", "Time Profiler", "--all-processes",
                            "--time-limit", "16s", "--output", trace],
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    time.sleep(6)
    run("xcrun", "simctl", "launch", udid, bundle)
    out, _ = rec.communicate(timeout=240)
    if not os.path.exists(trace):
        print(f"  trace failed: {out[-1500:]}", flush=True)
        return
    run("sudo", "chown", "-R", os.environ.get("USER", "runner"), trace, check=False)
    xml_path = os.path.join(OUT, f"{name}-time-profile.xml")
    with open(xml_path, "w") as f:
        r = subprocess.run(["xcrun", "xctrace", "export", "--input", trace, "--xpath",
                            '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]'],
                           stdout=f, stderr=subprocess.PIPE, text=True)
    if r.returncode != 0 or os.path.getsize(xml_path) == 0:
        print(f"  export failed: {r.stderr[-800:]} / record said: {out[-800:]}", flush=True)
        return
    summarize_profile(xml_path, name)


def summarize_profile(path, name):
    ids = {}

    def resolve(el):
        if el is None:
            return None
        ref = el.get("ref")
        return ids.get(ref, el) if ref else el

    samples = []  # (time s, weight ms, thread name, [frame names, leaf first], [binaries])
    for _, el in ET.iterparse(path, events=("end",)):
        if el.get("id"):
            ids[el.get("id")] = el
        if el.tag != "row":
            continue
        t = resolve(el.find("sample-time"))
        th = resolve(el.find("thread"))
        w = resolve(el.find("weight"))
        bt = resolve(el.find("backtrace"))
        if t is None or th is None or bt is None:
            continue
        frames, bins = [], []
        for fr in bt.findall("frame"):
            fr = resolve(fr)
            frames.append(fr.get("name") or fr.get("addr") or "?")
            b = resolve(fr.find("binary"))
            bins.append(b.get("name") if b is not None else "?")
        weight = int(w.text) / 1e6 if w is not None and w.text else 1.0
        samples.append((int(t.text) / 1e9, weight, th.get("fmt") or "", frames, bins))
    main = [s for s in samples if s[2].startswith("Main Thread") and f"({name}," in s[2]]
    others = Counter(s[2].split("(")[-1].split(",")[0] for s in samples)
    print(f"  busiest processes: {others.most_common(6)}")
    print(f"  {name}: {len(samples)} samples, {len(main)} on the main thread", flush=True)
    if not main:
        return
    start = min(s[0] for s in main)
    # Busy main thread over time, with the deepest frame from the app's own code.
    buckets = defaultdict(lambda: [0.0, Counter(), Counter()])
    for t, w, _, frames, bins in main:
        b = buckets[int((t - start) / 0.25)]
        b[0] += w
        own = next((f for f, bn in zip(frames, bins) if bn in (name, "UndersongCore") or name in bn), None)
        if own:
            b[1][own[:110]] += w
        b[2][f"{bins[0]}: {frames[0][:80]}" if frames else "?"] += w
    print("  main thread by 0.25 s since its first sample (busy ms; deepest own frame; top leaf):")
    for k in sorted(buckets)[:60]:
        busy, own, leaf = buckets[k]
        o = own.most_common(1)[0][0] if own else "-"
        lf = leaf.most_common(1)[0][0]
        print(f"    {k * 0.25:5.2f}s {busy:6.1f} ms | {o} | {lf}")
    # Inclusive time by frame over the first 8 s.
    early = [s for s in main if s[0] - start < 8]
    incl, own_incl, bin_self = Counter(), Counter(), Counter()
    for _, w, _, frames, bins in early:
        for f in set(frames):
            incl[f[:140]] += w
        for f, bn in zip(frames, bins):
            if bn == name or bn == "UndersongCore":
                own_incl[f[:140]] += w
        bin_self[bins[0] if bins else "?"] += w
    total = sum(s[1] for s in early)
    print(f"  main thread busy {total:.0f} ms in the first 8 s. By binary (self time):")
    for b, w in bin_self.most_common(12):
        print(f"    {w:7.1f} ms  {b}")
    print("  app frames, inclusive:")
    for f, w in sorted(own_incl.items(), key=lambda x: -x[1])[:40]:
        print(f"    {w:7.1f} ms  {f}")
    print("  all frames, inclusive:")
    for f, w in incl.most_common(60):
        print(f"    {w:7.1f} ms  {f}")


def main():
    udid = pick_device()
    run("xcrun", "simctl", "erase", udid)
    run("xcrun", "simctl", "boot", udid)
    run("xcrun", "simctl", "bootstatus", udid, "-b", timeout=600)
    # Let the new Simulator finish its own first-boot work before measuring: its first app
    # launch (any app) took 97 s on a fresh one.
    time.sleep(30)
    for warm in ("com.apple.Preferences", "com.apple.mobilesafari"):
        t = time.monotonic()
        run("xcrun", "simctl", "launch", udid, warm, check=False, timeout=600)
        print(f"warm-up: {warm} launched in {time.monotonic() - t:.1f} s", flush=True)
        time.sleep(8)
        run("xcrun", "simctl", "terminate", udid, warm, check=False)
    time.sleep(30)
    results = {}
    for name, bundle in APPS:
        app = os.path.join(PRODUCTS, f"{name}.app")
        print(f"{name}:", flush=True)
        times = {"first": [], "again": []}
        for i in range(2):
            reinstall(udid, app, bundle)
            times["first"].append(time_to_content(udid, bundle, f"{name}-first{i + 1}"))
            terminate(udid, bundle)
            times["again"].append(time_to_content(udid, bundle, f"{name}-again{i + 1}"))
            terminate(udid, bundle)
        results[name] = times
        trace_first_launch(udid, app, bundle, name)
        terminate(udid, bundle)
    with open(os.path.join(OUT, "results.json"), "w") as f:
        json.dump(results, f, indent=1)
    print(json.dumps(results), flush=True)


if __name__ == "__main__":
    main()
