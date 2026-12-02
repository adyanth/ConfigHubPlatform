#!/usr/bin/env python3
"""
End-to-end write benchmark for the v1.9 audit-lookup indexes (Database-Manager 1.9.3).

Drives the real ConfigHub push API so that every write goes through Hibernate Envers,
including ValidityAuditStrategy's per-collection-element lookup:

    SELECT ... FROM property_ctxlevel_audit
    WHERE properties_id = ? AND context_id = ? AND REVEND IS NULL FOR UPDATE

Each cycle uses its own key and runs four pushes:
  create   new key with 2 values (Dev;Laser;*, Prod;Laser;*)  -> 4 property_ctxlevel links added
  update   change both values                                -> property_audit only (control: index not involved)
  delvalue delete the Prod value                             -> 2 links removed
  delkey   delete the key and its remaining value            -> 2 links removed, key removed

Usage:
  bench_push.py --label baseline --seq 150 --threads 8 --per-thread 40 --out results/baseline.json
"""
import argparse
import json
import statistics
import threading
import time
import uuid

import requests

URL = "http://localhost:8080/rest/push/{acct}/{repo}"
HEADERS = {"Content-Type": "application/json", "Application-Name": "idxbench"}
CTX_A = "Dev;Laser;*"
CTX_B = "Prod;Laser;*"


def push(session, url, data):
    body = {"changeComment": "idxbench", "enableKeyCreation": True, "data": data}
    t0 = time.perf_counter()
    r = session.post(url, data=json.dumps(body), headers=HEADERS, timeout=300)
    dt = (time.perf_counter() - t0) * 1000.0
    err = None if r.status_code == 200 else f"{r.status_code} {r.headers.get('ETag', '')}"
    return dt, err


def cycle(session, url, key):
    out = {}
    out["create"] = push(session, url, [{"key": key, "push": True, "values": [
        {"context": CTX_A, "value": "v1"}, {"context": CTX_B, "value": "v1"}]}])
    out["update"] = push(session, url, [{"key": key, "values": [
        {"context": CTX_A, "value": "v2"}, {"context": CTX_B, "value": "v2"}]}])
    out["delvalue"] = push(session, url, [{"key": key, "values": [
        {"context": CTX_B, "opp": "delete"}]}])
    out["delkey"] = push(session, url, [{"key": key, "opp": "delete"}])
    return out


def summarize(samples):
    ops = {}
    for op in ("create", "update", "delvalue", "delkey"):
        lat = sorted(s[op][0] for s in samples if s[op][1] is None)
        errs = [s[op][1] for s in samples if s[op][1] is not None]
        if not lat:
            ops[op] = {"n": 0, "errors": len(errs), "error_samples": errs[:3]}
            continue
        q = lambda p: lat[min(len(lat) - 1, int(p * len(lat)))]
        ops[op] = {
            "n": len(lat), "errors": len(errs), "error_samples": errs[:3],
            "mean_ms": round(statistics.mean(lat), 1),
            "p50_ms": round(q(0.50), 1), "p95_ms": round(q(0.95), 1),
            "p99_ms": round(q(0.99), 1), "max_ms": round(lat[-1], 1),
        }
    return ops


def run_sequential(url, n, warmup, tag):
    s = requests.Session()
    for i in range(warmup):
        cycle(s, url, f"IDXBENCH_{tag}_warm_{i}")
    samples = []
    t0 = time.perf_counter()
    for i in range(n):
        samples.append(cycle(s, url, f"IDXBENCH_{tag}_seq_{i}"))
    wall = time.perf_counter() - t0
    return {"cycles": n, "wall_s": round(wall, 2),
            "cycles_per_s": round(n / wall, 2), "ops": summarize(samples)}


def run_concurrent(url, threads, per_thread, tag):
    samples, lock = [], threading.Lock()

    def worker(t):
        s = requests.Session()
        local = [cycle(s, url, f"IDXBENCH_{tag}_t{t}_{i}") for i in range(per_thread)]
        with lock:
            samples.extend(local)

    ths = [threading.Thread(target=worker, args=(t,)) for t in range(threads)]
    t0 = time.perf_counter()
    for th in ths:
        th.start()
    for th in ths:
        th.join()
    wall = time.perf_counter() - t0
    n = threads * per_thread
    return {"threads": threads, "cycles": n, "wall_s": round(wall, 2),
            "cycles_per_s": round(n / wall, 2), "ops": summarize(samples)}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--label", required=True)
    ap.add_argument("--account", default="Belvedere")
    ap.add_argument("--repo", default="ComponentRuntime")
    ap.add_argument("--seq", type=int, default=150)
    ap.add_argument("--warmup", type=int, default=10)
    ap.add_argument("--threads", type=int, default=8)
    ap.add_argument("--per-thread", type=int, default=40)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()

    url = URL.format(acct=a.account, repo=a.repo)
    tag = f"{a.label}_{uuid.uuid4().hex[:6]}"
    res = {"label": a.label, "started": time.strftime("%Y-%m-%dT%H:%M:%S")}
    res["sequential"] = run_sequential(url, a.seq, a.warmup, tag)
    print(json.dumps({"sequential": res["sequential"]}, indent=1))
    res["concurrent"] = run_concurrent(url, a.threads, a.per_thread, tag)
    print(json.dumps({"concurrent": res["concurrent"]}, indent=1))
    with open(a.out, "w") as f:
        json.dump(res, f, indent=1)


if __name__ == "__main__":
    main()
