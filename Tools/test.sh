#!/bin/bash
# Runs the core tests. Sample videos are made once with Tools/make-fixtures.sh.
cd "$(dirname "$0")/.."; export VV_FIXTURES="${VV_FIXTURES:-$PWD/.build/fixtures}"
[ -d "$VV_FIXTURES" ] || Tools/make-fixtures.sh "$VV_FIXTURES"
run() { swift test "$@" 2>&1 | sed $'s,\x1b\[[0-9;]*m,,g' | grep -vE '^\s*$|Compiling|Planning|should be located' >> .build/test.log; }
: > .build/test.log
# Playback is timed against the clock, so it runs without the conversions next to it.
if [ $# -gt 0 ]; then run "$@"; else run --filter PlaybackTests; run --skip PlaybackTests --skip-build; fi
grep -E 'error:|✘|recorded an issue|Test run with' .build/test.log | cut -c1-500 | head -40
