#!/usr/bin/env python3
"""
End-to-end repro: N parallel "regression" workers each create a value and then delete it
through ConfigHub's push API (POST /rest/push), the same pattern as Hydra teardowns.
Prints per-push latency percentiles and failures.

Only uses the Python standard library. Example (the Producer/Port regression pattern):
  python3 -I 03_churn.py --url http://dev-confighub:80 --token <Producer push token> \
      --context-prefix "DEV;Laser" --key Port --vdt Integer --workers 20 --iterations 30

--context-prefix must leave exactly ONE context level for the script to fill in, so it
matches the repository's depth. For a 3-level repo (e.g. Environment;Component;Instance)
give the first two levels, and the script adds "repro_w<N>" as the instance.

The token must allow push. With the default --key (a throwaway test key) the script creates
the key and keeps one permanent "anchor" value on it. With an existing key such as Port, pass
its real --vdt: a push sets the key's value type, so a wrong vdt would change the real key.
"""
import argparse
import os
import json
import statistics
import threading
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor

KEY = "Repro.LockContention"
VDT = "Text"
VALUE_BASE = None  # int -> numeric values (e.g. ports), None -> text values


def push(url, token, payload, timeout):
    req = urllib.request.Request(
        url.rstrip("/") + "/rest/push",
        data=json.dumps(payload).encode(),
        method="POST",
        headers={
            "Content-Type": "application/json",
            "Client-Token": token,
            "Application-Name": "lock-repro",
            "Client-Version": "repro",
        },
    )
    t0 = time.monotonic()
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            status, body = r.status, r.read().decode(errors="replace")
    except urllib.error.HTTPError as e:  # ConfigHub reports push failures as 304
        status, body = e.code, (e.headers.get("ETag") or e.read().decode(errors="replace"))
    except Exception as e:  # client read timeout (like Hydra's) or a connection error
        status = "timeout" if "timed out" in str(e).lower() else "error"
        body = repr(e)
    return time.monotonic() - t0, status, body


def value(ctx, v):
    return {"enableKeyCreation": True, "changeComment": "lock repro",
            "data": [{"key": KEY, "vdt": VDT, "values": [{"context": ctx, "value": v}]}]}


def val(w, i):
    if VALUE_BASE is not None:
        return str(VALUE_BASE + w)
    if VDT == "List":
        return json.dumps([f"repro-w{w}-{i}"])
    if VDT == "Map":
        return json.dumps({"repro": f"w{w}-{i}"})
    return f"{w}-{i}"


def delete(ctx):
    return {"data": [{"key": KEY, "values": [{"context": ctx, "opp": "delete"}]}]}


def main():
    global KEY, VDT, VALUE_BASE
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", required=True)
    ap.add_argument("--token", required=True)
    ap.add_argument("--context-prefix", required=True)
    ap.add_argument("--workers", type=int, default=20)
    ap.add_argument("--iterations", type=int, default=30)
    ap.add_argument("--timeout", type=float, default=45.0)
    ap.add_argument("--progress", type=float, default=10.0, help="seconds between progress lines")
    ap.add_argument("--key", default=KEY, help="key to churn (default: a throwaway test key)")
    ap.add_argument("--vdt", default=None, help="value data type; REQUIRED and must match for an existing key")
    ap.add_argument("--value-base", type=int, default=None,
                    help="send numeric values base+worker (e.g. 40000 for Port)")
    ap.add_argument("--instance-suffix", default="", help='e.g. "_behave" to look like Hydra instances')
    ap.add_argument("--mode", choices=("churn", "update"), default="churn",
                    help="churn: each worker creates+deletes its own value (teardown pattern). "
                         "update: all workers keep rewriting ONE shared value (reservation-key pattern); "
                         "--context-prefix is then the FULL context, e.g. 'ReproSpot;*'")
    a = ap.parse_args()

    custom = a.key != KEY
    if custom and not a.vdt:
        ap.error("--vdt is required with --key: a wrong vdt changes the real key's value type")
    KEY, VDT, VALUE_BASE = a.key, a.vdt or "Text", a.value_base
    if a.mode == "update":
        inst = lambda w: a.context_prefix
    else:
        inst = lambda w: f"{a.context_prefix};repro_w{w}{a.instance_suffix}"

    # One permanent value keeps the key alive. Otherwise the last delete also deletes
    # the key, and workers race to recreate it (a different, unrelated error).
    # (Not needed for an existing key such as Port, which has many other values.)
    if not custom and a.mode == "churn":
        anchor = f"{a.context_prefix};repro_anchor"
        print("anchor:", push(a.url, a.token, value(anchor, "anchor"), a.timeout)[1:])

    # Create the context levels (and, in update mode, the shared value) once, unmeasured.
    if a.mode == "update":
        print("create shared value:", push(a.url, a.token, value(inst(0), val(0, -1)), a.timeout)[1:])
    else:
        for w in range(a.workers):
            ctx = inst(w)
            push(a.url, a.token, value(ctx, val(w, 0)), a.timeout)
            push(a.url, a.token, delete(ctx), a.timeout)

    lat, fails, lock = [], [], threading.Lock()

    def worker(w):
        ctx = inst(w)
        for i in range(a.iterations):
            ops = [("set", value(ctx, val(w, i)))]
            if a.mode == "churn":
                ops.append(("del", delete(ctx)))
            for op, payload in ops:
                dt, status, body = push(a.url, a.token, payload, a.timeout)
                with lock:
                    lat.append(dt)
                    if status != 200:
                        fails.append((op, w, i, status, body[:120], round(dt, 1)))

    total = a.workers * a.iterations * (2 if a.mode == "churn" else 1)

    def summary(final):
        with lock:
            l, f = sorted(lat), list(fails)
        wall = time.monotonic() - t0
        kinds = {}
        for x in f:
            k = "timeout" if x[3] == "timeout" else str(x[3])
            kinds[k] = kinds.get(k, 0) + 1
        head = "\n" if final else ""
        if not l:
            print(f"{head}[{wall:5.0f}s] 0/{total} pushes done", flush=True)
            return
        q = lambda p: l[min(len(l) - 1, int(p * len(l)))]
        print(f"{head}[{wall:5.0f}s] done={len(l)}/{total} throughput={len(l)/wall:.2f}/s "
              f"p50={q(.50):.2f}s p95={q(.95):.2f}s p99={q(.99):.2f}s max={l[-1]:.2f}s "
              f"mean={statistics.mean(l):.2f}s failures={len(f)} {kinds}", flush=True)
        if final:
            for x in f[:20]:
                print("  ", x)

    t0 = time.monotonic()
    ex = ThreadPoolExecutor(a.workers)
    futures = [ex.submit(worker, w) for w in range(a.workers)]
    try:
        while not all(fu.done() for fu in futures):
            time.sleep(a.progress)
            summary(False)
    except KeyboardInterrupt:
        # In-flight pushes may block up to --timeout; report what finished and exit now.
        print("\ninterrupted: results so far (pushes still in flight are not counted)")
        summary(True)
        os._exit(130)
    summary(True)

if __name__ == "__main__":
    main()
