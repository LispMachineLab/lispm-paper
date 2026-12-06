#!/bin/sh
# Run from this extracted archive with /bin/sh; uses only public repos and synthetic fixtures.
set -eu
umask 077
export GIT_TERMINAL_PROMPT=0
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(mktemp -d "${TMPDIR:-/tmp}/lispm-v0101-repro.XXXXXXXX")
printf 'Output and isolated benchmark workdir: %s\n' "$out"
mkdir "$out/home" "$out/cache" "$out/tmp" "$out/results"
checkout() {
    name=$1
    sha=$2
    git init -q "$out/$name"
    git -C "$out/$name" fetch -q --depth 1 "https://github.com/LispMachineLab/$name.git" "$sha"
    git -C "$out/$name" checkout -q --detach FETCH_HEAD
    test "$(git -C "$out/$name" rev-parse HEAD)" = "$sha"
}
while read -r name sha; do
    checkout "$name" "$sha"
done < "$script_dir/repos.txt"
emacs_bin=$(command -v "${EMACS:-emacs}")
sbcl_bin=$(command -v sbcl)
python_bin=$(command -v python3)
export HOME="$out/home" XDG_CACHE_HOME="$out/cache" TMPDIR="$out/tmp"
export EMACS="$emacs_bin" EMACSLOADPATH="$out/lispm-auth:"
"$emacs_bin" --version | head -n 1
"$sbcl_bin" --version
make -C "$out/lispm-kernel" SBCL="$sbcl_bin"
"$out/lispm-kernel/build/lispm-kernel" --version
module() {
    "$emacs_bin" -Q --batch -L "$out/lispm-desktop/lisp" -L "$out/lispm-ui" -l lispm-desktop-term "$@"
}
cohort() {
    name=$1
    terms=$2
    filler=$3
    (
        cd "$out/lispm-kernel"
        "$python_bin" scripts/bench-sessions.py --repeats 12 --terminals "$terms" --count 256 --filler "$filler" \
            --output "$out/results/$name.json" --agent "$out/lispm-agent/lisp" --ui "$out/lispm-ui" \
            --desktop "$out/lispm-desktop/lisp"
    )
}
module -f lispm-desktop-term-batch-download
module --eval '(unless (and (lispm-desktop-term-ready-p) (equal (lispm-desktop-term-source-version) "96cf7cdfe25df0e7") (equal (lispm-desktop-term--pinned-sha256) "ee5087d5247083da1c428fc25234c5ef43ada3d7ea0ed230340f6853ffe1676c")) (kill-emacs 1))'
for batch in 1 2 3 4 5; do cohort "session-8term-$batch" 8 128; done
cohort session-0term 0 128
cohort session-large-0term 0 615
printf "Raw JSON: %s\n" "$out/results"
