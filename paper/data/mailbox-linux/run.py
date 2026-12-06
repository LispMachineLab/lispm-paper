#!/usr/bin/env python3
"""Run paired mailbox trials and store per-process and per-round samples."""
import argparse, json, lzma, os, pathlib, platform, statistics, subprocess, time

P = pathlib.Path(__file__).resolve().parent
VERSIONS = (
    ('v0.10.0', 'old', 'f0353fc66a8683456007d51cdc112abe511dc491', 'sb-concurrency-mailbox'),
    ('v0.10.1', 'new', '1a4d0fa7d8286acc0c846b27f975cd452de51178', 'native-futex'),
)
parser = argparse.ArgumentParser()
parser.add_argument('--sbcl', required=True)
parser.add_argument('--sbcl-home', required=True)
parser.add_argument('--rounds', type=int, default=12)
parser.add_argument('--cpus', default=None, help='Comma-separated allowed CPUs; taskset equivalent.')
parser.add_argument('--output', default=str(P/'results'))
args = parser.parse_args()
out = pathlib.Path(args.output).resolve()
out.mkdir(parents=True, exist_ok=False)
if args.cpus:
    os.sched_setaffinity(0, {int(cpu) for cpu in args.cpus.split(',')})
env = os.environ.copy()
env['SBCL_HOME'] = os.path.abspath(args.sbcl_home)
env['XDG_CACHE_HOME'] = str(out/'cache')
cmd = [os.path.abspath(args.sbcl), '--noinform', '--non-interactive', '--no-sysinit',
       '--no-userinit', '--load', str(P/'bench.lisp')]
tags = {}
for tag, dirname, commit, _ in VERSIONS:
    repo = P/'repos'/dirname
    git = lambda *a: subprocess.check_output(['git', *a], cwd=repo, text=True).strip()
    assert git('rev-parse', 'HEAD') == git('rev-parse', tag+'^{commit}') == commit
    assert not git('status', '--porcelain', '--untracked-files=no')
    tags[tag] = commit

cpuinfo = pathlib.Path('/proc/cpuinfo').read_text()
models = sorted({line.split(':',1)[1].strip() for line in cpuinfo.splitlines()
                 if line.startswith('model name') and ':' in line})
metadata = dict(
    command=['sbcl', *cmd[1:-1], 'bench.lisp'], harness='bench.lisp',
    versions=tags, paired_rounds=args.rounds,
    cpu_models=models, logical_cpus=sorted(os.sched_getaffinity(0)),
    os=platform.platform(), os_release=platform.freedesktop_os_release(),
    arch=platform.machine(),
    sbcl=subprocess.check_output([cmd[0], '--version'], text=True, env=env).strip(),
    python=platform.python_version(),
    warmup=dict(ping_round_trips=2500, fan_producers=4, fan_messages_per_producer=8000),
    measured=dict(ping_round_trips=12000, fan_producers=4, fan_messages_per_producer=50000),
    credit_sink='not measured', timing='Linux clock_gettime(CLOCK_MONOTONIC) in nanoseconds via SB-UNIX:CLOCK-GETTIME; SBCL get-internal-run-time for CPU',
)
(out/'metadata.json').write_text(json.dumps(metadata, indent=2) + '\n')

def run(v):
    tag, dirname, commit, mode = v
    before = time.monotonic_ns()
    p = subprocess.run(cmd, env=env, cwd=P/'repos'/dirname, capture_output=True, text=True, timeout=90)
    after = time.monotonic_ns()
    if p.returncode:
        raise RuntimeError(f'{tag} rc={p.returncode}\n{p.stdout[-2500:]}\n{p.stderr[-12000:]}')
    rows = {fields[1]: fields[2:] for line in p.stdout.splitlines()
            if line.startswith('MB ') and (fields := line.split())}
    hz, cpu_hz, observed_mode = rows.pop('config')
    assert observed_mode == mode
    hz, cpu_hz = map(int, (hz, cpu_hz))
    n, ping_wall, ping_cpu, ping_gc = map(int, rows.pop('ping'))
    f, each, fan_wall, fan_cpu, fan_gc = map(int, rows.pop('fan'))
    rtt, sender_end = (list(map(int, rows.pop(key))) for key in ('rtt', 'sender-end'))
    assert not rows and len(rtt) == n == 12000 and f == 4 and each == 50000
    assert len(sender_end) == f and min(rtt + sender_end) >= 0
    def quantile(samples, idx):
        return sorted(samples)[max(0, (len(samples)*idx + 99)//100 - 1)]
    return dict(version=tag, commit=commit, mailbox_backend=mode, tick_hz=hz, cpu_tick_hz=cpu_hz,
                process_duration_ns=after-before,
                ping=dict(n=n, wall_ticks=ping_wall, cpu_ticks=ping_cpu, sbcl_gc_run_time_delta=ping_gc,
                          verified=True, round_trip_ticks=rtt, median_round_trip_ticks=statistics.median(rtt),
                          p95_round_trip_ticks=quantile(rtt,95), p99_round_trip_ticks=quantile(rtt,99),
                          max_round_trip_ticks=max(rtt)),
                fan=dict(producers=f, per_producer=each, n=f*each, wall_ticks=fan_wall,
                         cpu_ticks=fan_cpu, sbcl_gc_run_time_delta=fan_gc,
                         sender_finish_ticks=sender_end, verified=True))

# Populate separate ASDF caches, then time new processes. Never run two at once.
for v in VERSIONS:
    run(v)
all_rows = []
with lzma.open(out/'trials.jsonl.xz', 'wt') as raw:
    for round_no in range(1, args.rounds+1):
        order = VERSIONS if round_no % 2 else VERSIONS[::-1]
        for position, v in enumerate(order,1):
            row = run(v)
            row.update(round=round_no, position=position)
            raw.write(json.dumps(row, separators=(',',':')) + '\n')
            raw.flush()
            all_rows.append(row)
            print(round_no, position, v[0],
                  f"ping={row['ping']['wall_ticks']/row['tick_hz']:.4f}s",
                  f"fan={row['fan']['wall_ticks']/row['tick_hz']:.4f}s", flush=True)
def stats(s):
    q = statistics.quantiles(s, n=4, method='inclusive')
    return dict(median=statistics.median(s), q25=q[0], q75=q[2], min=min(s), max=max(s))
summary = {}
for tag, _, _, _ in VERSIONS:
    subset = [r for r in all_rows if r['version'] == tag]
    summary[tag] = dict(
        ping_wall_ms=stats([r['ping']['wall_ticks']*1000/r['tick_hz'] for r in subset]),
        ping_run_median_rtt_us=stats([r['ping']['median_round_trip_ticks']*1e6/r['tick_hz'] for r in subset]),
        ping_run_p95_rtt_us=stats([r['ping']['p95_round_trip_ticks']*1e6/r['tick_hz'] for r in subset]),
        ping_run_p99_rtt_us=stats([r['ping']['p99_round_trip_ticks']*1e6/r['tick_hz'] for r in subset]),
        fan_wall_ms=stats([r['fan']['wall_ticks']*1000/r['tick_hz'] for r in subset]),
        fan_million_messages_sec=stats([r['fan']['n']*r['tick_hz']/r['fan']['wall_ticks']/1e6 for r in subset]),
    )
pairs = [[r for r in all_rows if r['round'] == i] for i in range(1,args.rounds+1)]
def pairs_delta(field):
    return [100*(next(r[field]['wall_ticks']/r['tick_hz'] for r in pair if r['version']=='v0.10.1')/
                 next(r[field]['wall_ticks']/r['tick_hz'] for r in pair if r['version']=='v0.10.0')-1)
            for pair in pairs]
summary['paired_change_pct'] = dict(ping_wall=stats(pairs_delta('ping')),fan_wall=stats(pairs_delta('fan')))
(out/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
