# Makefile for lispm-paper (arXiv Preprint & Reproducible Benchmarks)
# Enforces explicit timeouts on every command per workspace policy.

TIMEOUT ?= /opt/homebrew/bin/timeout
LATEXMK ?= /Library/TeX/texbin/latexmk
PDFLATEX ?= /Library/TeX/texbin/pdflatex
PYTHON ?= /opt/homebrew/bin/python3
SBCL ?= /opt/homebrew/bin/sbcl
EMACS ?= /opt/homebrew/bin/emacs

PAPER_DIR := paper
MAIN_TEX := main.tex
MAIN_PDF := $(PAPER_DIR)/main.pdf
ARXIV_TAR := dist/lispm-arxiv.tar.gz

.PHONY: all pdf arxiv bench bench-sessions bench-micro bench-exec bench-harness bench-real-trace clean

all: pdf

pdf:
	$(TIMEOUT) 120 $(LATEXMK) -pdf -cd -interaction=nonstopmode -halt-on-error $(PAPER_DIR)/$(MAIN_TEX)

arxiv: pdf
	$(TIMEOUT) 60 zsh scripts/package_arxiv.sh $(ARXIV_TAR)

bench: bench-micro bench-sessions bench-exec bench-harness

bench-micro:
	$(TIMEOUT) 120 $(SBCL) --non-interactive --no-sysinit --no-userinit --load scripts/bench_csp_micro.lisp

bench-sessions:
	$(TIMEOUT) 240 $(PYTHON) scripts/run_session_benchmarks.py

bench-exec:
	$(TIMEOUT) 120 $(EMACS) -Q --batch -l scripts/bench_exec_search.el

bench-harness:
	$(TIMEOUT) 120 $(EMACS) -Q --batch -l scripts/bench_harness.el

bench-real-trace:
	$(TIMEOUT) 120 $(EMACS) -Q --batch -l scripts/bench_real_trace.el

clean:
	$(TIMEOUT) 30 $(LATEXMK) -c -cd $(PAPER_DIR)/$(MAIN_TEX)
	/bin/rm -rf dist
