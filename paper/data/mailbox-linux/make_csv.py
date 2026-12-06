#!/usr/bin/env python3
"""Flatten the measured JSONL into one CSV row per fresh process."""
import argparse
import csv
import json
import lzma
import pathlib

p = argparse.ArgumentParser()
p.add_argument("results", type=pathlib.Path)
args = p.parse_args()

with lzma.open(args.results / "trials.jsonl.xz", "rt") as raw:
    trials = [json.loads(line) for line in raw]
rows = []
for t in trials:
    ping, fan, hz = t["ping"], t["fan"], t["tick_hz"]
    rows.append(dict(
        round=t["round"], position=t["position"], version=t["version"],
        commit=t["commit"], backend=t["mailbox_backend"], tick_hz=hz, cpu_tick_hz=t["cpu_tick_hz"],
        ping_round_trips=ping["n"], ping_wall_ticks=ping["wall_ticks"], ping_cpu_ticks=ping["cpu_ticks"],
        ping_gc_delta=ping["sbcl_gc_run_time_delta"], ping_rtt_median_ticks=ping["median_round_trip_ticks"],
        ping_rtt_p95_ticks=ping["p95_round_trip_ticks"], ping_rtt_p99_ticks=ping["p99_round_trip_ticks"],
        ping_rtt_max_ticks=ping["max_round_trip_ticks"],
        fan_producers=fan["producers"], fan_per_producer=fan["per_producer"], fan_wall_ticks=fan["wall_ticks"],
        fan_cpu_ticks=fan["cpu_ticks"], fan_gc_delta=fan["sbcl_gc_run_time_delta"],
        producer_end_ticks=" ".join(str(v) for v in fan["sender_finish_ticks"]),
        process_duration_ns=t["process_duration_ns"], ping_verified=ping["verified"], fan_verified=fan["verified"],
    ))
with (args.results / "trials.csv").open("w", newline="") as out:
    writer = csv.DictWriter(out, fieldnames=list(rows[0]))
    writer.writeheader()
    writer.writerows(rows)
