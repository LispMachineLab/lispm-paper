# Makefile for lispm-paper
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

.PHONY: all pdf bench bench-sessions bench-micro bench-exec clean

all: pdf

pdf:
	$(TIMEOUT) 120 $(LATEXMK) -pdf -cd -interaction=nonstopmode -halt-on-error $(PAPER_DIR)/$(MAIN_TEX)

bench: bench-micro bench-sessions bench-exec

bench-micro:
	$(TIMEOUT) 120 $(SBCL) --non-interactive --no-sysinit --no-userinit --load scripts/bench_csp_micro.lisp

bench-sessions:
	$(TIMEOUT) 180 $(PYTHON) scripts/run_session_benchmarks.py

bench-exec:
	$(TIMEOUT) 120 $(EMACS) -Q --batch -l scripts/bench_exec_search.el

clean:
	$(TIMEOUT) 30 $(LATEXMK) -C -cd $(PAPER_DIR)/$(MAIN_TEX)
