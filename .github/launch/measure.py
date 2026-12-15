#!/usr/bin/env python3
"""Launch timing for the Release builds, on a fresh Simulator (see launch-profile.yml).

For each app: when each step of a launch came (the app logs them, see LaunchClock), the
first launch after install and launches after it, with a picture of the screen; then a
Time Profiler trace of a first launch, and what the main thread was doing meanwhile.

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


def launch_once(udid, bundle, label, wait=12.0, args=()):
    """Launches the app and logs when each launch step came (the app's own "launch:" lines,
    timed from its process start), what it printed first, and a picture of the screen."""
    import threading
    shot = os.path.join(OUT, "shot.png")
    t0 = time.monotonic()
    proc = subprocess.Popen(["xcrun", "simctl", "launch", "--console-pty", udid, bundle, *args],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
    lines = []

    def read():
        for line in proc.stdout:
            lines.append((time.monotonic() - t0, line.rstrip()))

    threading.Thread(target=read, daemon=True).start()
    time.sleep(wait)
    s0 = time.monotonic()
    run("xcrun", "simctl", "io", udid, "screenshot", "--type=png", shot, check=False)
    took = time.monotonic() - s0
    proc.terminate()
    marks = [l for _, l in lines if "launch:" in l]
    print(f"  {label}:", flush=True)
    for m in marks:
        print(f"    {m.split('launch:', 1)[1].strip()}")
    for _, l in lines:
        if "] tab:" in l:
            print(f"    {l.split('tab:', 1)[1].strip()}")
    if not marks:
        print("    (no launch marks)")
    ours = [(t, l) for t, l in lines if "[Undersong]" in l and "launch:" not in l and "] tab:" not in l]
    for t, l in ours[:12]:
        print(f"      {t:6.2f}s host | {l[:160]}")
    noise = sum(1 for _, l in lines if l.startswith("CoreData:"))
    if noise:
        first_noise = next(t for t, l in lines if l.startswith("CoreData:"))
        print(f"      ({noise} CoreData lines, the first {first_noise:.2f} s after the launch command)")
    if os.path.exists(shot):
        print(f"    THUMB {label}-{wait:.0f}s {thumbnail(shot)}  (screenshot took {took:.1f} s)")
    return marks


def terminate(udid, bundle):
    run("xcrun", "simctl", "terminate", udid, bundle, check=False)
    time.sleep(2)


def reinstall(udid, app, bundle):
    run("xcrun", "simctl", "uninstall", udid, bundle, check=False)
    run("xcrun", "simctl", "install", udid, app)
    time.sleep(3)


# MARK: - Time Profiler

def film_launch(udid, app, bundle, name):
    """A screen recording of a fresh launch, as frames every 0.25 s in the log: what the
    launch looks like from the tap to the home screen."""
    import base64
    import glob
    import signal
    reinstall(udid, app, bundle)
    video = os.path.join(OUT, f"{name}-launch.mp4")
    rec = subprocess.Popen(["xcrun", "simctl", "io", udid, "recordVideo", "--codec=h264", "--force", video],
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    time.sleep(3)
    t0 = time.monotonic()
    run("xcrun", "simctl", "launch", udid, bundle)
    print(f"  {name}: simctl launch returned after {time.monotonic() - t0:.2f} s", flush=True)
    time.sleep(5)
    rec.send_signal(signal.SIGINT)
    try:
        rec.wait(timeout=60)
    except subprocess.TimeoutExpired:
        rec.kill()
    if not os.path.exists(video):
        print(f"  no video: {rec.stdout.read()[-400:] if rec.stdout else ''}")
        return
    frames = os.path.join(OUT, f"{name}-frames")
    os.makedirs(frames, exist_ok=True)
    here = os.path.dirname(os.path.abspath(__file__))
    r = run("swift", os.path.join(here, "frames.swift"), video, "2.5", "0.25", "28", frames, check=False, timeout=300)
    if r.returncode != 0:
        print(f"  frames failed: {r.stderr[-600:]}")
    for path in sorted(glob.glob(os.path.join(frames, "*.jpg"))):
        with open(path, "rb") as f:
            print(f"    FRAME {name}-{os.path.basename(path)[:-4]} {base64.b64encode(f.read()).decode()}")


def trace_first_launch(udid, app, bundle, name):
    """A Time Profiler trace of a fresh launch, recorded by xctrace on the Simulator."""
    reinstall(udid, app, bundle)
    installed = run("xcrun", "simctl", "get_app_container", udid, bundle, "app").stdout.strip()
    trace = os.path.join(OUT, f"{name}-first-launch.trace")
    try:
        r = run("xcrun", "xctrace", "record", "--template", "Time Profiler", "--device", udid,
                "--time-limit", "12s", "--output", trace, "--launch", "--", installed, check=False, timeout=180)
        print(f"  xctrace record: exit {r.returncode}: {(r.stdout + r.stderr)[-600:]}", flush=True)
    except subprocess.TimeoutExpired:
        print("  xctrace record timed out", flush=True)
        return
    if not os.path.exists(trace):
        return
    xml_path = os.path.join(OUT, f"{name}-time-profile.xml")
    with open(xml_path, "w") as f:
        r = subprocess.run(["xcrun", "xctrace", "export", "--input", trace, "--xpath",
                            '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]'],
                           stdout=f, stderr=subprocess.PIPE, text=True, timeout=300)
    if r.returncode != 0 or os.path.getsize(xml_path) == 0:
        print(f"  export failed: {r.stderr[-600:]}", flush=True)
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
    # The app's process goes by its display name ("Capiche Live"): the busiest one here.
    others = Counter(s[2].split("(")[-1].split(",")[0] for s in samples)
    print(f"  busiest processes: {others.most_common(6)}")
    app_process = others.most_common(1)[0][0] if others else name
    threads = Counter(s[2] for s in samples if f"({app_process}," in s[2])
    print(f"  its threads: {[(t[:60], n) for t, n in threads.most_common(5)]}")
    main = [s for s in samples if f"({app_process}," in s[2] and ("Main Thread" in s[2] or s[2].startswith("main"))]
    if not main and threads:
        # Thread names vary by Xcode: the one with the most samples is the main thread at launch.
        top = threads.most_common(1)[0][0]
        main = [s for s in samples if s[2] == top]
    print(f"  {name}: {len(samples)} samples, {len(main)} on its main thread", flush=True)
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
    for name, bundle in APPS:
        app = os.path.join(PRODUCTS, f"{name}.app")
        print(f"{name}:", flush=True)
        for i in range(2):
            reinstall(udid, app, bundle)
            launch_once(udid, bundle, f"{name}-fresh-install-{i + 1}")
            terminate(udid, bundle)
            launch_once(udid, bundle, f"{name}-again-{i + 1}", wait=8)
            terminate(udid, bundle)
    # The first switch to Watch, with text input made ahead (as shipped) and without.
    name, bundle = APPS[0]
    print("Capiche, first switch to Watch (5 s after the tabs appear):", flush=True)
    for i in range(3):
        for label, extra in (("prewarmed", ()), ("not-prewarmed", ("-UndersongTestNoPrewarm", "YES"))):
            terminate(udid, bundle)
            launch_once(udid, bundle, f"watch-{label}-{i + 1}", wait=9,
                        args=("-UndersongTestOpenWatchAfter", "5", *extra))
    terminate(udid, bundle)
    for name, bundle in APPS:
        try:
            film_launch(udid, os.path.join(PRODUCTS, f"{name}.app"), bundle, name)
        except Exception as e:
            print(f"  {name} film: {e}", flush=True)
        terminate(udid, bundle)
    for name, bundle in APPS:
        try:
            trace_first_launch(udid, os.path.join(PRODUCTS, f"{name}.app"), bundle, name)
        except Exception as e:  # The timings above are the main result.
            print(f"  {name} trace: {e}", flush=True)
        terminate(udid, bundle)


if __name__ == "__main__":
    main()
