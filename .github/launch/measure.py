#!/usr/bin/env python3
"""Launch timing for the Release builds, on a fresh Simulator (see launch-profile.yml).

For each app: how long the screen stays on the plain launch color after a tap on the icon,
the first launch after install and launches after it, read from screenshots; then a Time
Profiler trace of a first launch, and what the main thread was doing while nothing showed.

Usage: measure.py <products dir>   (Release-iphonesimulator, with Capiche.app and Undersong.app)
"""
import json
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


def time_to_content(udid, bundle, label, limit=25.0):
    """Seconds from launch until the screen shows anything but the launch color."""
    shot = os.path.join(OUT, "shot.png")
    t0 = time.monotonic()
    run("xcrun", "simctl", "launch", udid, bundle)
    launched = time.monotonic() - t0
    first = None
    shots = 0
    while time.monotonic() - t0 < limit:
        taken = time.monotonic() - t0
        run("xcrun", "simctl", "io", udid, "screenshot", "--type=png", shot)
        shots += 1
        if not shows_launch_color(shot):
            first = taken
            break
    if first is not None:
        # What showed first, and a moment later (the home screen or the waiting orb).
        os.replace(shot, os.path.join(OUT, f"{label}-first.png"))
        time.sleep(3)
        run("xcrun", "simctl", "io", udid, "screenshot", "--type=png", os.path.join(OUT, f"{label}-3s-later.png"))
    shown = f"{first:.2f} s" if first is not None else f"over {limit:.0f} s"
    print(f"  {label}: launch color for {shown} (simctl launch returned after {launched:.2f} s, {shots} screenshots)", flush=True)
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
    reinstall(udid, app, bundle)
    trace = os.path.join(OUT, f"{name}-first-launch.trace")
    r = run("xcrun", "xctrace", "record", "--template", "Time Profiler", "--device", udid,
            "--time-limit", "12s", "--output", trace, "--launch", "--", app, check=False, timeout=240)
    if not os.path.exists(trace):
        print(f"  trace failed: {r.stdout[-800:]} {r.stderr[-800:]}", flush=True)
        return
    xml_path = os.path.join(OUT, f"{name}-time-profile.xml")
    with open(xml_path, "w") as f:
        subprocess.run(["xcrun", "xctrace", "export", "--input", trace, "--xpath",
                        '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]'], stdout=f, check=False)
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
    main = [s for s in samples if s[2].startswith("Main Thread")]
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
    # Let the new Simulator finish its own first-boot work before measuring.
    time.sleep(45)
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
