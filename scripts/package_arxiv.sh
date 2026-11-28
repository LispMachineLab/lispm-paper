#!/usr/bin/env bash
set -euo pipefail

export PATH="/Library/TeX/texbin:/opt/homebrew/bin:${PATH}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
OUT_TAR="${1:-dist/lispm-arxiv.tar.gz}"
ABS_TAR="${ROOT_DIR}/${OUT_TAR}"
PDFLATEX_BIN="${PDFLATEX:-$(command -v pdflatex)}"
STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/lispm-arxiv-stage.XXXXXX")"
VERIFY_DIR="$(mktemp -d "${TMPDIR:-/tmp}/lispm-arxiv-verify.XXXXXX")"

cleanup() {
  rm -rf "${STAGE_DIR}" "${VERIFY_DIR}"
}
trap cleanup EXIT

mkdir -p "${STAGE_DIR}/sections" "${STAGE_DIR}/figures" "$(dirname "${ABS_TAR}")"

cp "${ROOT_DIR}/paper/main.tex" "${STAGE_DIR}/"
cp "${ROOT_DIR}/paper/main.bbl" "${STAGE_DIR}/"
cp "${ROOT_DIR}/paper/arxiv.sty" "${STAGE_DIR}/"
cp "${ROOT_DIR}/paper/sections/"*.tex "${STAGE_DIR}/sections/"
cp "${ROOT_DIR}/paper/figures/"*.tex "${STAGE_DIR}/figures/"

tar -C "${STAGE_DIR}" -czf "${ABS_TAR}" .

# Verify standalone arXiv AutoTeX compilation (pure pdflatex x3 with pre-built .bbl, no bibtex)
tar -C "${VERIFY_DIR}" -xzf "${ABS_TAR}"
(
  cd "${VERIFY_DIR}"
  "${PDFLATEX_BIN}" -interaction=nonstopmode -halt-on-error main.tex >/dev/null
  "${PDFLATEX_BIN}" -interaction=nonstopmode -halt-on-error main.tex >/dev/null
  "${PDFLATEX_BIN}" -interaction=nonstopmode -halt-on-error main.tex >/dev/null
  if grep -E "LaTeX Warning: Citation .* undefined|LaTeX Warning: Reference .* undefined" main.log; then
    echo "ERROR: Undefined citations or references in standalone arXiv build!" >&2
    exit 1
  fi
)

echo "Verified arXiv AutoTeX bundle: ${ABS_TAR} ($(wc -c < "${ABS_TAR}" | tr -d ' ') bytes)"
