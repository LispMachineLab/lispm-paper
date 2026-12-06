# LispM Kernel v0.10.1 — ELS 2027 review and replication package

The revised manuscript is an ACM SIG review draft. It uses the signed LispM Kernel v0.10.1 source tag (1a4d0fa7d8286acc0c846b27f975cd452de51178) and describes newly recorded experiments. The original repository, earlier draft, and legacy data were not edited.

## Read or rebuild

- **main.tex** is the manuscript. Evaluation and numeric tables are separate included files.
- **audit-v0101.md** documents the prose review and where the evidence stops.
- **data/session-macos/** contains 84 paired repetitions from the formal session, pinned dependencies, and reproduction instructions. Only the local checkout path is normalized in the JSON. The earlier pilot session is not part of this package.
- **data/mailbox-linux/** contains 24 timed process records in 12 alternating version pairs, every individual round-trip latency, a CSV view, environment metadata and the benchmark code. It uses no model calls, external IPC, or private transcripts.
- **data/paper-session-summary.json**, **table-*.tex** and **measurement-values.tex** are derived from the raw records. The two README files under data give platform requirements and commands. Do not run the Mac runner in a non-isolated home or substitute personal logs.

Check the artifact and rebuild the tables (on macOS, use shasum -a 256 -c SHA256SUMS if sha256sum is unavailable):

```sh
sha256sum -c SHA256SUMS
python3 generate_tables.py
latexmk -pdf -interaction=nonstopmode -halt-on-error main.tex
```

The build needs a recent TeX Live with acmart, ACM-Reference-Format.bst and TikZ. Tectonic can also compile main.tex. Running the formatter or regenerating tables does not rerun the measurements. Percentiles in manuscript tables are descriptive, not confidence intervals.

Before submitting: confirm the affiliation city/country, funding, any additional AI-use history, and simultaneous-review status. The [ELS call](https://european-lisp-symposium.org/2027/index.html) and [ethics rules](https://european-lisp-symposium.org/pepms.html) apply. Archive the data at a durable identifier if you plan to submit publicly. No submission or public deposit was made in this revision.
