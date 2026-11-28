# Makefile for lispm-paper (arXiv Preprint & Reproducible Benchmarks)
# Enforces explicit timeouts on every command and supports both macOS and Linux/CI.

export PATH := /opt/homebrew/bin:/Library/TeX/texbin:$(PATH)

TIMEOUT  ?= $(shell command -v timeout || command -v gtimeout)
LATEXMK  ?= $(shell command -v latexmk)
PDFLATEX ?= $(shell command -v pdflatex)
PYTHON   ?= $(shell command -v python3)
SBCL     ?= $(shell command -v sbcl)
EMACS    ?= $(shell command -v emacs)

PAPER_DIR := paper
MAIN_TEX  := main.tex
MAIN_PDF  := $(PAPER_DIR)/main.pdf
ARXIV_TAR := dist/lispm-arxiv.tar.gz

.PHONY: all pdf arxiv bench bench-sessions bench-micro bench-exec bench-harness bench-real-trace clean

all: pdf

pdf:
	$(TIMEOUT) 120 $(LATEXMK) -pdf -cd -interaction=nonstopmode -halt-on-error $(PAPER_DIR)/$(MAIN_TEX)

arxiv: pdf
	$(TIMEOUT) 60 bash scripts/package_arxiv.sh $(ARXIV_TAR)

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
	rm -rf dist
