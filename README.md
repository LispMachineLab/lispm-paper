# lispm-paper

Academic papers, arXiv source bundles, and reproducible evaluation artifacts for the **[LispM](https://lispm.ai)** ecosystem (`LispMachineLab`).

## Paper 1 — Systems / Runtime Track

**Title:** *LispM: A Live-Image AI Agent Runtime with a Lock-Free CSP Sidecar Kernel*  
**Format:** Self-contained Two-Column **arXiv Preprint** (`paper/arxiv.sty` + `main.bbl` AutoTeX-ready)  
**Recommended arXiv Categories:** Primary `cs.OS` (Operating Systems); Cross-list `cs.AI`, `cs.PL`, `cs.MA`  
**Compiled PDF:** [`paper/main.pdf`](paper/main.pdf)  
**Uploadable arXiv Bundle:** `dist/lispm-arxiv.tar.gz` (built & AutoTeX-verified via `make arxiv`)

### Core Contributions
1. **Live-Image Agent Harness ([`lispm-agent`](https://github.com/LispMachineLab/lispm-agent), 40,792 LoC Elisp):** Inverts conventional external agent harnesses by hosting agents as lightweight event-loop objects inside GNU Emacs, unifying editable Org-mode context buffers (with KV prefix-cache round-trip guarantees), dirty-buffer undo semantics, replayable policy-mediated Lisp actions (`run_lisp`), out-of-tree Git turn journals (`journal.git`), monotonic delegation ceilings, and Symbolics Genera-style condition/restart recovery.
2. **Lock-Free CSP Sidecar Kernel ([`lispm-kernel`](https://github.com/LispMachineLab/lispm-kernel) v0.9, 4,604 LoC SBCL CL + 2,857 LoC Elisp):** Eliminates GNU Emacs's single-threaded evaluation and GC stalls without modifying Emacs's C core by offloading parallel compute/I/O over a zero-eval S-expression wire protocol to an isolated SBCL Common Lisp sidecar built with **zero domain mutexes** (`mbox`, one-shot `cancel-token` broadcast gates, 4 MiB byte-budgeted `credit-sink` with wait-free control bypass, persistent work-helping `work-group` pools, single-owner `P_scheduler`, and a 64-bit CAS `wakeup-pipe` unifying POSIX `SIGCHLD` with `poll(2)` cancellation).
3. **Split-Responsibility Coherence:** Preserves live unsaved editor state across process boundaries via epoch-versioned immutable session caches (`P_cache`) and hybrid parallel repository search (`search-files` delegating dirty open buffers back to Emacs).
4. **Empirical Evaluation (Apple M1 Max, GNU Emacs 31.1, SBCL 2.6.9):**
   - **12-Repeat Session Discovery & Real 314.7 MiB Trace:** Across 12 alternating runs of 256 transcripts (68.6 MB) + 8 streaming terminals, cuts median max UI stall from **196.31 ms** in pure Elisp (and **6.64 ms** in mutex sidecar v0.8) to **0.54 ms** (IQR `[0.40, 0.68]` ms; **366x** and **12.4x** lower) with **0 ms** host GC. On an anonymized 203-file real developer trace (**314.73 MiB**, max file **107.99 MiB**), cuts max UI stall from **311.92 ms** to **0.25 ms** (**1,268x** lower).
   - **CSP Microbenchmarks:** Scales wire + `P_scheduler` round-trip dispatch from **47.1 kreq/s** (16 us p50 at `C=1`) to **150.0 kreq/s** (628 us p99 at `C=64`); settles `cancel-token` gates in **27 us** (p50) and `poll(2)` subprocess cancellations in **0.58 ms** (p50); strictly enforces **4,194,304 B** peak chunk buffering while 200 urgent control messages bypass in **<= 1.0 us** (p99).
   - **Subprocess Burst Ablation & Coherent Search:** Cuts 32-way `git` burst p95 stall by **298x** over Emacs async `make-process` (**0.23 ms** vs. **69.45 ms**), proves via ablation that inheriting the sidecar environment halves submission GC max spikes (**18.55 ms** -> **8.65 ms**), and cuts 202-file (6.47 MB) repository regex search p95 stall by **211x** (**0.34 ms** vs. **72.12 ms**) while preserving dirty open-buffer accuracy.
   - **In-Image Harness & Context Scaling (§6.4):** `run_lisp` collapses 41–50 sequential JSON tool turns and ~45.5k prompt tokens on 40-file refactoring into **1 turn** and **255 tokens** (**178x** smaller), adding only **~3.7 ms** per deterministic replay pass across 10 human approvals; incremental prefix-folded Org parsing (`lispm-transcript--folded`) parses 120k-token sessions in **3.49 ms** (**11.3x** faster than cold re-parse) with 100% byte-exact round-tripping.

---

## Repository Layout

```text
lispm-paper/
├── Makefile                        # Build PDF, arXiv bundle, and benchmark suites (explicit timeouts)
├── LICENSE                         # AGPL-3.0-or-later (code/scripts); CC BY 4.0 (manuscript/figures)
├── paper/
│   ├── arxiv.sty                   # Self-contained two-column arXiv preprint style
│   ├── main.tex                    # Master LaTeX entry point
│   ├── main.bbl                    # Pre-generated BibTeX output required by arXiv AutoTeX
│   ├── main.pdf                    # Compiled arXiv preprint PDF (12 pages)
│   ├── references.bib              # Verified bibliography source
│   ├── figures/                    # Native TikZ / PGFPlots vector figures
│   │   ├── fig_arch.tex
│   │   ├── fig_ui_stall.tex
│   │   ├── fig_csp_scaling.tex
│   │   ├── fig_offload_workloads.tex
│   │   └── fig_harness.tex
│   └── sections/
│       ├── 01-intro.tex
│       ├── 02-background.tex
│       ├── 03-harness.tex
│       ├── 04-kernel.tex
│       ├── 05-subsystems.tex
│       ├── 06-eval.tex
│       └── 07-discussion-related.tex
├── data/                           # Anonymized measured benchmark JSON artifacts
│   ├── v08-mutex-reference.json
│   ├── v09-csp-session-0term.json
│   ├── v09-csp-session-8term.json
│   ├── real-trace-bench.json
│   ├── csp-microbench.json
│   ├── exec-search-bench.json
│   └── harness-bench.json
└── scripts/                        # Packaging & reproducible benchmark harnesses
    ├── package_arxiv.sh            # Packages dist/lispm-arxiv.tar.gz & tests pure-pdflatex AutoTeX build
    ├── run_session_benchmarks.py   # Builds isolated v0.9 kernel & runs 12x 0/8-terminal session scans
    ├── bench_real_trace.el         # Anonymized real developer trace benchmark
    ├── bench_csp_micro.lisp        # SBCL microbenchmark for P_scheduler, cancel!, and credit-sink
    ├── bench_exec_search.el        # Emacs 31 benchmark for 32x git burst, env ablation & 202-file search
    └── bench_harness.el            # Emacs 31 benchmark for schema size, run_lisp replay & Org folding
```

## Building, Packaging for arXiv, and Reproducing

```sh
make pdf              # Compile paper/main.pdf via latexmk
make arxiv            # Build & AutoTeX-verify dist/lispm-arxiv.tar.gz for direct upload to arxiv.org
make bench-micro      # Re-run SBCL CSP microbenchmarks -> data/csp-microbench.json
make bench-sessions   # Rebuild v0.9 binary & run 12x 0/8-terminal session scans -> data/v09-*.json
make bench-exec       # Re-run subprocess burst, env ablation & search -> data/exec-search-bench.json
make bench-harness    # Re-run schema, run_lisp replay & Org parse scaling -> data/harness-bench.json
make bench-real-trace # Re-run anonymized local session trace scan -> data/real-trace-bench.json
```

## Citation

```bibtex
@article{kung2026lispm,
  title   = {LispM: A Live-Image AI Agent Runtime with a Lock-Free CSP Sidecar Kernel},
  author  = {Kung, Ryan},
  journal = {arXiv preprint},
  year    = {2026}
}
```

## Planned Paper Series Roadmap

- [x] **Paper 1 (Systems / Runtime):** *LispM: A Live-Image AI Agent Runtime with a Lock-Free CSP Sidecar Kernel*
- [ ] **Paper 2 (PL / SE):** *Lisp Under Policy: Replayable Effect-Mediated Code Actions and Live-Image Grounding* (`lispm-lisp.el`, `lispm-ground.el`)
- [ ] **Paper 3 (HCI / UIST):** *The Buffer Is the Context: Editable LLM Contexts, Presentations, and Reactive Multi-Agent Spatial Awareness* (`lispm-transcript.el`, `lispm-spotlight.el`, `lispm-office`)
- [ ] **Paper 4 (Multi-Agent):** *Zero-Modification Interoperability and Monotonic Delegation Across Heterogeneous CLI Agents* (`lispm-agents-bridge.el`, `lispm-collab.el`)
- [ ] **Paper 5 (Security):** *Defense-in-Depth for Extensible Agent Harnesses: Toxic Flows, Rug-Pull Pinning, and Host-Socket Confinement* (`lispm-security`, `lispm-sandbox.el`)
- [ ] **Paper 6 (Small LM):** *Sub-200K Parameter Typed Intent Routing with Non-Regression Promotion Gates* (`lispm-llm`)
