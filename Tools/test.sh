#!/bin/bash
# Runs the core tests. Sample videos are made once with Tools/make-fixtures.sh.
cd "$(dirname "$0")/.."; export VV_FIXTURES="${VV_FIXTURES:-$PWD/.build/fixtures}"
[ -d "$VV_FIXTURES" ] || Tools/make-fixtures.sh "$VV_FIXTURES"
run() { swift test "$@" 2>&1 | sed $'s,\x1b\[[0-9;]*m,,g' | grep -vE '^\s*$|Compiling|Planning|should be located'; }
L=.build/test.log
# The suites share nothing, so they run side by side.
if [ $# -gt 0 ]; then run "$@" > $L; else
  swift build --build-tests 2>&1 | grep error: > $L
  for s in Vault Host Playback Send; do run --skip-build --filter ${s}Tests > $L.$s & done; wait; cat $L.Vault $L.Host $L.Playback $L.Send >> $L; fi
grep -E 'error:|✘|recorded an issue|Test run with' .build/test.log | cut -c1-500 | head -40
