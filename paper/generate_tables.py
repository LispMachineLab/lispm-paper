#!/usr/bin/env python3
"""Verify raw trial records and generate the two LaTeX results tables."""
import hashlib
import json
import lzma
import math
import statistics as stat
import sys
from pathlib import Path
from session_summary import summarize, summarize_raw, distribution

BASE = Path(__file__).resolve().parent
DATA = BASE / "data"
SBCL_COMMITS = {
    "v0.10.0": "f0353fc66a8683456007d51cdc112abe511dc491",
    "v0.10.1": "1a4d0fa7d8286acc0c846b27f975cd452de51178",
}

def fmt(n):
    return f"{n:.2f}"

def interval(d):
    return f'{fmt(d["median"])} [{fmt(d["q1"])}, {fmt(d["q3"])}]'

def records(directory):
    with lzma.open(directory / "trials.jsonl.xz", "rt") as f:
        rows = [json.loads(line) for line in f]
    assert len(rows) == 24
    groups = {v: [] for v in SBCL_COMMITS}
    pairs = [(rows[i], rows[i + 1]) for i in range(0, len(rows), 2)]
    for i, pair in enumerate(pairs, 1):
        order = ("v0.10.0", "v0.10.1") if i % 2 else ("v0.10.1", "v0.10.0")
        assert tuple(r["version"] for r in pair) == order
        for j, r in enumerate(pair, 1):
            p, f = r["ping"], r["fan"]
            v = r["version"]
            assert r["round"] == i and r["position"] == j and r["commit"] == SBCL_COMMITS[v]
            assert r["tick_hz"] == 1_000_000_000
            assert r["mailbox_backend"] == ("sb-concurrency-mailbox" if v=="v0.10.0" else "native-futex")
            assert p["verified"] is True and f["verified"] is True
            assert p["n"] == len(p["round_trip_ticks"]) == 12_000
            assert (f["producers"], f["per_producer"], f["n"]) == (4, 50_000, 200_000)
            rtts = sorted(p["round_trip_ticks"])
            assert p["median_round_trip_ticks"] == stat.median(rtts)
            assert p["p99_round_trip_ticks"] == rtts[math.ceil(len(rtts)*0.99)-1]
            assert p["max_round_trip_ticks"] == max(rtts)
            groups[v].append(r)
    summary = {}
    measures = {
        "ping_wall_ms": lambda r: r["ping"]["wall_ticks"]/1e6,
        "ping_run_median_rtt_us": lambda r: r["ping"]["median_round_trip_ticks"]/1e3,
        "ping_run_p99_rtt_us": lambda r: r["ping"]["p99_round_trip_ticks"]/1e3,
        "fan_wall_ms": lambda r: r["fan"]["wall_ticks"]/1e6,
        "fan_million_messages_sec": lambda r: 200_000/(r["fan"]["wall_ticks"]/1e9)/1e6,
    }
    published=json.loads((directory/"summary.json").read_text())
    for v in groups:
        summary[v]={k:distribution([measure(r) for r in groups[v]]) for k,measure in measures.items()}
        for k,d in summary[v].items():
            for a,b in (("median","median"),("q1","q25"),("q3","q75")):
                assert math.isclose(d[a],published[v][k][b],rel_tol=1e-8,abs_tol=5e-6),(v,k,a)
    for key, field in (("ping_wall","ping"),("fan_wall","fan")):
        values=[]
        for a,b in pairs:
            old,new=sorted([a,b],key=lambda r:r["version"])
            values.append(100*(new[field]["wall_ticks"]/old[field]["wall_ticks"]-1))
        summary[key]=distribution(values)
        assert math.isclose(summary[key]["median"],published["paired_change_pct"][key]["median"],rel_tol=1e-8)
        assert math.isclose(summary[key]["worst"],published["paired_change_pct"][key]["max"],rel_tol=1e-8)
    return summary

def write_session(report):
    header=r"""\begin{table*}[t]
\caption{Cold session discovery on macOS. The eight-stream configuration pools five batches of 12 pairs. The other configurations have 12 pairs each. Times are in ms. Brackets give the interquartile range across per-run maxima. MiB denotes logical fixture size.}
\label{tab:session}
\centering
\begin{tabular}{@{}llrrr@{}}
\toprule
Fixture and terminal streams & Reader & Wall median & Median run max [IQR] & Highest run max \\
\midrule
"""
    lines = []
    for x in report:
        title=f'{x["fixture_bytes"]/2**20:.2f} MiB, {x["terminal_streams"]} streams'
        for name,m in (("Elisp","elisp-cold"),("v0.10.1 sidecar","kernel-cold")):
            row=x["modes"][m]
            d=row["max_probe_lateness_ms"]
            lines.append(" & ".join([title if name=="Elisp" else "",name,
                fmt(row["elapsed_ms"]["median"]),interval(d),fmt(d["worst"])])+r" \\")
        if x is not report[-1]:
            lines.append(r"\addlinespace")
    return header+"\n".join(lines)+"\n"+r"""\bottomrule
\end{tabular}
\end{table*}
"""

def write_mailbox(summary):
    header=r"""\begin{table*}[t]
\caption{In-process Linux mailbox benchmark. Each version was measured 12 times. Values are median [IQR] across runs, except the typical RTT row, which shows the median of per-run medians.}
\label{tab:mailbox}
\centering
\begin{tabular}{@{}lrr@{}}
\toprule
Measure & v0.10.0 & v0.10.1 \\
\midrule
"""
    rows=(("Ping-pong wall (ms)","ping_wall_ms",interval),
          (r"Typical RTT ($\mu$s)","ping_run_median_rtt_us",lambda d:fmt(d["median"])),
          (r"Per-run p99 RTT ($\mu$s)","ping_run_p99_rtt_us",interval),
          ("Fan-in wall (ms)","fan_wall_ms",interval),
          ("Fan-in (million messages/s)","fan_million_messages_sec",interval))
    return header+"\n".join(" & ".join((label, fun(summary["v0.10.0"][key]),fun(summary["v0.10.1"][key])))+r" \\" for label,key,fun in rows)+"\n"+r"""\bottomrule
\end{tabular}
\end{table*}
"""

def main():
    rawdir=DATA/"session-macos/raw"
    files=[rawdir/f"session-8term-{n}.json" for n in range(1,6)]
    batches=[summarize(p) for p in files]
    raw=[json.loads(p.read_text()) for p in files]
    assert len({x["generated_at"] for x in raw})==5
    assert all(x["host"]==raw[0]["host"] for x in raw)
    combined=raw[0].copy()
    combined.update(repeats=60, orders=sum((x["orders"] for x in raw), []),
                    runs=sum((x["runs"] for x in raw), []), summary={})
    for mode in ("elisp-cold","kernel-cold","elisp-warm","kernel-warm"):
        c=[next(c for c in r["results"] if c["mode"]==mode) for r in combined["runs"]]
        combined["summary"][mode]={"elapsed_ms":stat.median(x["elapsed_ms"] for x in c),
                                   "max_ms":stat.median(x["probe"]["max"] for x in c)}
    report=[summarize(rawdir/"session-0term.json"),summarize_raw(combined,"five-equal-eight-terminal-batches"),
            summarize(rawdir/"session-large-0term.json")]
    assert [(r["terminal_streams"],r["fill"]) for r in report]==[(0,128),(8,128),(0,615)]
    assert all(x["host"]==raw[0]["host"] and x["emacs"]==report[1]["emacs"] for x in report)
    summary=records(DATA/"mailbox-linux")
    (BASE/"table-session.tex").write_text(write_session(report))
    (BASE/"table-mailbox.tex").write_text(write_mailbox(summary))
    r8=report[1]["modes"]
    rbig=report[2]["modes"]
    values={
        "EightElispMax":fmt(r8["elisp-cold"]["max_probe_lateness_ms"]["median"]),
        "EightKernelMax":fmt(r8["kernel-cold"]["max_probe_lateness_ms"]["median"]),
        "EightElispWall":fmt(r8["elisp-cold"]["elapsed_ms"]["median"]),
        "EightKernelWall":fmt(r8["kernel-cold"]["elapsed_ms"]["median"]),
        "EightWorst":fmt(r8["kernel-cold"]["max_probe_lateness_ms"]["worst"]),
        "EightWallPct":f"{report[1]['cold_wall_difference_percent']:.1f}",
        "EightElispWarm":fmt(r8["elisp-warm"]["elapsed_ms"]["median"]),
        "EightKernelWarm":fmt(r8["kernel-warm"]["elapsed_ms"]["median"]),
        "LargeElispMax":fmt(rbig["elisp-cold"]["max_probe_lateness_ms"]["median"]),
        "LargeKernelMax":fmt(rbig["kernel-cold"]["max_probe_lateness_ms"]["median"]),
        "LargeElispWall":fmt(rbig["elisp-cold"]["elapsed_ms"]["median"]),
        "LargeKernelWall":fmt(rbig["kernel-cold"]["elapsed_ms"]["median"]),
        "FanPairedPct":fmt(abs(summary["fan_wall"]["median"])),
        "FanWorstPct":fmt(summary["fan_wall"]["worst"]),
        "PingPairedPct":fmt(summary["ping_wall"]["median"]),
    }
    (BASE/"measurement-values.tex").write_text(
        "".join(chr(92)+"newcommand{"+chr(92)+name+"}{"+value+"}"+chr(10)
                for name,value in values.items()))
    (DATA/"paper-session-summary.json").write_text(json.dumps({"pooled_and_controls":report,"eight_stream_batches":batches},indent=2)+"\n")
    print("PASS: 84 session repetitions and 24 mailbox runs; recomputed both tables from individual trials.")

if __name__=="__main__":
    main()
