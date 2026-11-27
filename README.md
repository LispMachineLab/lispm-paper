# lispm-paper

Academic papers and reproducible evaluation artifacts for the **[LispM](https://lispm.ai)** ecosystem (`LispMachineLab`).

## Current Paper (Paper 1 — Systems / Runtime Track)

**Title:** *LispM: An Image-Native AI Agent Runtime with a Lock-Free CSP Sidecar Kernel*  
**Format:** ACM `sigplan` 10pt dual-column (EuroSys / SOSP / USENIX ATC style)  
**Compiled PDF:** [`paper/main.pdf`](paper/main.pdf)

### Core Contributions
1. **Image-Native Agent Harness (`lispm-agent`):** Inverts conventional external agent harnesses by hosting agents as lightweight event-loop objects inside GNU Emacs, unifying editable Org-mode context buffers (with KV prefix-cache round-trip guarantees), dirty-buffer undo semantics, replayable policy-mediated Lisp actions (`run_lisp`), out-of-tree Git turn journals (`journal.git`), monotonic delegation ceilings, and Symbolics Genera-style condition/restart recovery.
2. **Lock-Free CSP Sidecar Kernel (`lispm-kernel` v0.9):** Eliminates GNU Emacs's single-threaded evaluation and GC stalls without modifying Emacs's C core by offloading parallel compute/I/O over a zero-eval S-expression wire protocol to an isolated SBCL Common Lisp sidecar built with **zero domain mutexes** (`mbox`, one-shot `cancel-token` broadcast gates, 4 MiB byte-budgeted `credit-sink` with wait-free control bypass, persistent work-helping `work-group` pools, single-owner `P_scheduler`, and a 64-bit CAS `wakeup-pipe` unifying POSIX `SIGCHLD` with `poll(2)` cancellation).
3. **Split-Responsibility Coherence:** Preserves live unsaved editor state across process boundaries via epoch-versioned immutable session caches (`P_cache`) and hybrid parallel repository search (`search-files` delegating dirty open buffers back to Emacs).
4. **Empirical Evaluation (Apple M1 Max, GNU Emacs 31.1, SBCL 2.6.9):**
   - **256-Session Discovery (68.6 MB JSONL + 8 Active Streaming Terminals):** Cuts median max UI stall from **193.97 ms** in pure Elisp (and **6.64 ms** in mutex sidecar v0.8) to **0.76 ms** (**254x** and **8.7x** lower) with **0 ms** host Emacs GC.
   - **CSP Microbenchmarks:** Scales wire + `P_scheduler` round-trip dispatch from **52.3 kreq/s** (14 us p50 at $C=1$) to **153.8 kreq/s** (566 us p99 at $C=64$); settles `cancel-token` gates in **27 us** (p50) and `poll(2)` subprocess cancellations in **0.51 ms** (p50); strictly enforces **4,194,304 B** peak chunk buffering while bypassing urgent control messages in **2.0 us**.
   - **Subprocess Burst & Coherent Codebase Search:** Reduces p95 UI stall by **148x** over Emacs async `make-process` on 32-way `git` bursts (**0.36 ms** vs. **53.48 ms**) and by **139x** on 202-file (6.47 MB) repository regex search (**0.52 ms** vs. **72.23 ms**).

---

## Repository Layout

```text
lispm-paper/
├── Makefile                        # Build PDF and re-run all benchmark suites (with explicit timeouts)
├── paper/
│   ├── main.tex                    # Master LaTeX entry point
│   ├── main.pdf                    # Compiled publication PDF
│   ├── references.bib              # Verified bibliography
│   ├── figures/                    # Native TikZ / PGFPlots vector figures
│   │   ├── fig_arch.tex            # Dual-Lisp split-kernel & CSP topology diagram
│   │   ├── fig_ui_stall.tex        # 3-generation UI stall comparison (0 & 8 active terminals)
│   │   ├── fig_csp_scaling.tex     # CSP scheduler throughput & latency scaling
│   │   └── fig_offload_workloads.tex # Subprocess burst & coherent search responsiveness
│   └── sections/
│       ├── 01-intro.tex
│       ├── 02-background.tex
│       ├── 03-harness.tex
│       ├── 04-kernel.tex
│       ├── 05-subsystems.tex
│       ├── 06-eval.tex
│       └── 07-discussion-related.tex
├── data/                           # Raw measured benchmark JSON reports
│   ├── v08-mutex-reference.json
│   ├── v09-csp-session-0term.json
│   ├── v09-csp-session-8term.json
│   ├── csp-microbench.json
│   └── exec-search-bench.json
└── scripts/                        # Reproducible benchmark harnesses
    ├── run_session_benchmarks.py   # Builds isolated v0.9 kernel & runs 0/8-terminal session scans
    ├── bench_csp_micro.lisp        # SBCL microbenchmark for P_scheduler, cancel!, and credit-sink
    └── bench_exec_search.el        # Emacs 31 benchmark for 32x git burst and 202-file hybrid search
```

## Building and Reproducing

```sh
make pdf          # Compile paper/main.pdf via latexmk
make bench-micro  # Re-run SBCL CSP microbenchmarks -> data/csp-microbench.json
make bench-sessions # Rebuild v0.9 binary & run 0/8-terminal session scans -> data/v09-*.json
make bench-exec   # Re-run subprocess burst & search benchmarks -> data/exec-search-bench.json
```

## Planned Paper Series Roadmap

- [x] **Paper 1 (Systems / Runtime):** *LispM: An Image-Native AI Agent Runtime with a Lock-Free CSP Sidecar Kernel*
- [ ] **Paper 2 (PL / SE):** *Lisp Under Policy: Replayable Effect-Mediated Code Actions and Live-Image Grounding* (`lispm-lisp.el`, `lispm-ground.el`)
- [ ] **Paper 3 (HCI / UIST):** *The Buffer Is the Context: Editable LLM Contexts, Presentations, and Reactive Multi-Agent Spatial Awareness* (`lispm-transcript.el`, `lispm-spotlight.el`, `lispm-office`)
- [ ] **Paper 4 (Multi-Agent):** *Zero-Modification Interoperability and Monotonic Delegation Across Heterogeneous CLI Agents* (`lispm-agents-bridge.el`, `lispm-collab.el`)
- [ ] **Paper 5 (Security):** *Defense-in-Depth for Extensible Agent Harnesses: Toxic Flows, Rug-Pull Pinning, and Host-Socket Confinement* (`lispm-security`, `lispm-sandbox.el`)
- [ ] **Paper 6 (Small LM):** *Sub-200K Parameter Typed Intent Routing with Non-Regression Promotion Gates* (`lispm-llm`)
