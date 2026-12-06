#!/usr/bin/env python3
"""Recalculate paper summaries from untouched v0.10.1 runner records."""
import json
import statistics as stat
import sys
from pathlib import Path

modes = ("elisp-cold", "kernel-cold", "elisp-warm", "kernel-warm")

def distribution(xs):
    q1, _, q3 = stat.quantiles(xs, n=4, method="inclusive")
    return {"median": stat.median(xs), "q1": q1, "q3": q3, "worst": max(xs)}

def summarize(path):
    return summarize_raw(json.loads(path.read_text()), path.name)

def summarize_raw(raw, source):
    runs = raw["runs"]
    orders = [r["environment"]["order"] for r in runs]
    assert raw["repeats"] == len(runs) and len(runs) in (12,60)
    assert orders == [o for _ in range(len(runs)//2) for o in ("elisp-first", "kernel-first")]
    assert raw["orders"] == orders
    environment = runs[0]["environment"]
    result = {"source": source, "number_of_repetitions": len(runs),
              "host": raw["host"], "emacs": environment["emacs"],
              "fixture_files": environment["fixture_files"],
              "fixture_bytes": environment["fixture_bytes"],
              "fill": environment["filler_lines_per_file"],
              "terminal_streams": environment["terminals"],
              "dispatch": environment["scheduler"],
              "probe_interval_ms": environment["probe_interval_ms"],
              "modes": {}}
    assert result["fixture_files"] == 256 and result["probe_interval_ms"] == 2
    for r in runs:
        e = r["environment"]
        assert all(e[k] == environment[k] for k in (
            "emacs", "fixture_files", "fixture_bytes", "filler_lines_per_file",
            "terminals", "scheduler", "probe_interval_ms"))
        assert len(r["results"]) == 4 and {c["mode"] for c in r["results"]} == set(modes)
    for m in modes:
        rows = [next(c for c in r["results"] if c["mode"] == m) for r in runs]
        assert all(c["rows"] == result["fixture_files"] for c in rows)
        assert all(c["probe"]["samples"] > 0 for c in rows)
        if m.startswith("kernel"):
            hit = 0 if m.endswith("cold") else result["fixture_files"]
            assert all(c["summary"]["cached"] == hit for c in rows)
        wall = distribution([c["elapsed_ms"] for c in rows])
        lateness = distribution([c["probe"]["max"] for c in rows])
        assert abs(wall["median"] - raw["summary"][m]["elapsed_ms"]) <= 0.000501
        assert abs(lateness["median"] - raw["summary"][m]["max_ms"]) <= 0.000501
        result["modes"][m] = {"elapsed_ms": wall, "max_probe_lateness_ms": lateness,
                                "median_host_gcs": stat.median([c["gcs"] for c in rows])}
    result["cold_wall_difference_percent"] = 100 * (
        result["modes"]["kernel-cold"]["elapsed_ms"]["median"]
        / result["modes"]["elisp-cold"]["elapsed_ms"]["median"] - 1)
    return result

def main():
    paths = [Path(arg) for arg in sys.argv[1:]]
    assert paths, "usage: session_summary.py DATA.json [DATA.json ...]"
    print(json.dumps([summarize(p) for p in paths], indent=2))

if __name__ == "__main__":
    main()
