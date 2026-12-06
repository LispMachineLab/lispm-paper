# lispm-paper

Manuscripts and reproducible experiments for [LispM](https://lispm.ai).

## Current draft

**Offloading Session Discovery from the Emacs Lisp Thread: The LispM Common Lisp Sidecar**

Ryan Kung · 2026 · ACM SIG-format review draft

- [Compiled PDF](paper/main.pdf) · [LaTeX entry point](paper/main.tex)
- [Reproduce the results](paper/README.md) · [Recorded data](paper/data/) · [Audit notes](paper/audit-v0101.md)

The current study uses LispM Kernel v0.10.1. It reports 84 paired macOS
session scans and a separate in-process Linux mailbox experiment. With eight
terminal streams (60 pairs), the median of the per-run maximum Emacs timer
lateness was 203.99 ms with synchronous Elisp and 1.05 ms with the sidecar.
Median cold scan time rose from 205.97 ms to 277.70 ms. These are batch timer
measurements, not keyboard or display latency.

```sh
make verify   # Verify artifact hashes and regenerate the tables
make pdf      # Build paper/main.pdf with a recent TeX Live (acmart, TikZ)
```

The previous [IEEE draft and its artifacts](https://github.com/LispMachineLab/lispm-paper/tree/cf8f2e2b855252c404fca01c5707e759e87cb69c)
are historical. The top-level `data/` and `scripts/` and the unused
`paper/sections/` and `paper/figures/` are retained for the older experiments;
they are not inputs to the current results. The existing `make bench-*`
targets run the older harnesses.

## Citation

```bibtex
@techreport{kung2026lispm,
  author = {Kung, Ryan},
  title  = {Offloading Session Discovery from the {Emacs Lisp} Thread:
            The {LispM Common Lisp} Sidecar},
  institution = {LispMachineLab},
  year   = {2026},
  url    = {https://github.com/LispMachineLab/lispm-paper/blob/main/paper/main.pdf}
}
```

## Planned Paper Series Roadmap

- [x] **Paper 1 (Systems / Runtime):** *Offloading Session Discovery from the Emacs Lisp Thread*
- [ ] **Paper 2 (PL / SE):** *Lisp Under Policy: Replayable Effect-Mediated Code Actions and Live-Image Grounding* (`lispm-lisp.el`, `lispm-ground.el`)
- [ ] **Paper 3 (HCI / UIST):** *The Buffer Is the Context: Editable LLM Contexts, Presentations, and Reactive Multi-Agent Spatial Awareness* (`lispm-transcript.el`, `lispm-spotlight.el`, `lispm-office`)
- [ ] **Paper 4 (Multi-Agent):** *Zero-Modification Interoperability and Monotonic Delegation Across Heterogeneous CLI Agents* (`lispm-agents-bridge.el`, `lispm-collab.el`)
- [ ] **Paper 5 (Security):** *Defense-in-Depth for Extensible Agent Harnesses: Toxic Flows, Rug-Pull Pinning, and Host-Socket Confinement* (`lispm-security`, `lispm-sandbox.el`)
- [ ] **Paper 6 (Small LM):** *Sub-200K Parameter Typed Intent Routing with Non-Regression Promotion Gates* (`lispm-llm`)
