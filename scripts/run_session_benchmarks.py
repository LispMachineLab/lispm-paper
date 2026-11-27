#!/usr/bin/env python3
"""Build lispm-kernel v0.9.0 into data/bin/ and run 0-terminal and 8-terminal
session discovery benchmarks, preserving v0.8 mutex-kernel reference summaries."""

import json
import os
from pathlib import Path
import subprocess
import sys

PAPER_ROOT = Path(__file__).resolve().parent.parent
AGENTS_ROOT = PAPER_ROOT.parent
KERNEL_ROOT = AGENTS_ROOT / "lispm-kernel"
DATA_DIR = PAPER_ROOT / "data"
BIN_DIR = DATA_DIR / "bin"
KERNEL_BIN = BIN_DIR / "lispm-kernel"


def build_kernel():
    BIN_DIR.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, LISPM_KERNEL_OUTPUT=str(KERNEL_BIN))
    cmd = [
        "/opt/homebrew/bin/sbcl",
        "--non-interactive",
        "--no-sysinit",
        "--no-userinit",
        "--load",
        str(KERNEL_ROOT / "scripts" / "build.lisp"),
    ]
    print("Building lispm-kernel v0.9.0 into", KERNEL_BIN, file=sys.stderr)
    subprocess.run(cmd, env=env, cwd=KERNEL_ROOT, check=True, timeout=90)


def run_bench(terminals, out_path):
    cmd = [
        sys.executable,
        str(KERNEL_ROOT / "scripts" / "bench-sessions.py"),
        "--emacs",
        "/opt/homebrew/bin/emacs",
        "--repeats",
        "4",
        "--terminals",
        str(terminals),
        "--agent",
        str(AGENTS_ROOT / "lisp_machine" / "lisp"),
        "--ui",
        str(AGENTS_ROOT / "lispm-ui"),
        "--desktop",
        str(AGENTS_ROOT / "lispm-desktop" / "lisp"),
        "--output",
        str(out_path),
        "--timeout",
        "90",
    ]
    # Point bench-sessions.py at our isolated build via symlink or env
    # Wait: bench-sessions.py checks ROOT/build/lispm-kernel if present, else runs make.
    # Let's check if we can invoke session-discovery.el directly via the exact same logic
    # so we never touch KERNEL_ROOT/build!
    return run_session_discovery_clean(terminals, out_path)


def run_session_discovery_clean(terminals, out_path, repeats=4):
    import platform
    import resource
    import statistics
    import time

    modes = ("elisp-cold", "kernel-cold", "elisp-warm", "kernel-warm")
    load_path = [
        str(KERNEL_ROOT / "lisp"),
        str(AGENTS_ROOT / "lisp_machine" / "lisp"),
        str(AGENTS_ROOT / "lispm-ui"),
        str(AGENTS_ROOT / "lispm-desktop" / "lisp"),
    ]
    orders = ["elisp-first" if i % 2 == 0 else "kernel-first" for i in range(repeats)]
    runs = []
    for idx, order in enumerate(orders, 1):
        print(f"[terminals={terminals}] run {idx}/{repeats} ({order}) ...", file=sys.stderr)
        env = dict(
            os.environ,
            LISPM_KERNEL_PROGRAM=str(KERNEL_BIN),
            LISPM_BENCH_COUNT="256",
            LISPM_BENCH_FILLER="128",
            LISPM_BENCH_TERMINALS=str(terminals),
            LISPM_BENCH_ORDER=order,
        )
        cmd = ["/opt/homebrew/bin/emacs", "-Q", "--batch"]
        for p in load_path:
            cmd += ["-L", p]
        cmd += ["-l", str(KERNEL_ROOT / "bench" / "session-discovery.el")]
        before = resource.getrusage(resource.RUSAGE_CHILDREN)
        t0 = time.time()
        completed = subprocess.run(
            cmd,
            env=env,
            cwd=KERNEL_ROOT,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=90,
        )
        elapsed = time.time() - t0
        after = resource.getrusage(resource.RUSAGE_CHILDREN)
        if completed.returncode != 0:
            sys.stderr.write(completed.stderr[-4000:])
            raise RuntimeError(f"Emacs failed ({completed.returncode}) on terminals={terminals}")
        lines = completed.stdout.splitlines()
        report = json.loads(lines[lines.index("BENCH-JSON") + 1])
        report["process_resources"] = {
            "wall_seconds": round(elapsed, 3),
            "user_cpu_seconds": round(after.ru_utime - before.ru_utime, 3),
            "system_cpu_seconds": round(after.ru_stime - before.ru_stime, 3),
        }
        runs.append(report)

    summary = {}
    for mode in modes:
        cases = [next(r for r in run["results"] if r["mode"] == mode) for run in runs]
        summary[mode] = {
            "elapsed_ms": round(statistics.median([c["elapsed_ms"] for c in cases]), 3),
            "elapsed_min_ms": round(min([c["elapsed_ms"] for c in cases]), 3),
            "elapsed_max_ms": round(max([c["elapsed_ms"] for c in cases]), 3),
            "p50_ms": round(statistics.median([c["probe"]["p50"] for c in cases]), 3),
            "p95_ms": round(statistics.median([c["probe"]["p95"] for c in cases]), 3),
            "p99_ms": round(statistics.median([c["probe"]["p99"] for c in cases]), 3),
            "max_ms": round(statistics.median([c["probe"]["max"] for c in cases]), 3),
            "worst_max_ms": round(max([c["probe"]["max"] for c in cases]), 3),
            "gcs": round(statistics.median([c["gcs"] for c in cases]), 3),
            "gc_ms": round(statistics.median([c["gc_ms"] for c in cases]), 3),
            "rows": cases[0]["rows"],
        }

    payload = {
        "kernel_version": "0.9.0-csp",
        "repeats": repeats,
        "terminals": terminals,
        "orders": orders,
        "summary": summary,
        "runs": runs,
    }
    out_path.write_text(json.dumps(payload, indent=2) + "\n")
    print(f"Wrote {out_path}", file=sys.stderr)
    return summary


def export_v08_reference():
    v08_0 = json.loads((KERNEL_ROOT / "docs" / "session-benchmark.json").read_text())
    v08_8 = json.loads((KERNEL_ROOT / "docs" / "session-benchmark-terminals.json").read_text())
    ref = {
        "source": "lispm-kernel/docs/session-benchmark*.json (2026-11-02 mutex kernel v0.8)",
        "terminals_0": v08_0["summary"],
        "terminals_8": v08_8["summary"],
    }
    out = DATA_DIR / "v08-mutex-reference.json"
    out.write_text(json.dumps(ref, indent=2) + "\n")
    print(f"Wrote {out}", file=sys.stderr)


def main():
    build_kernel()
    export_v08_reference()
    s0 = run_bench(0, DATA_DIR / "v09-csp-session-0term.json")
    try:
        s8 = run_bench(8, DATA_DIR / "v09-csp-session-8term.json")
    except Exception as exc:
        print(f"Warning: 8-terminal run skipped/failed: {exc}", file=sys.stderr)
        s8 = None
    print("0-term v0.9 summary:", json.dumps(s0, indent=2))
    if s8:
        print("8-term v0.9 summary:", json.dumps(s8, indent=2))


if __name__ == "__main__":
    main()
