#!/bin/bash
# Runs the core tests. Sample videos are made once with Tools/make-fixtures.sh.
cd "$(dirname "$0")/.."; export VV_FIXTURES="${VV_FIXTURES:-$PWD/.build/fixtures}"
[ -d "$VV_FIXTURES" ] || Tools/make-fixtures.sh "$VV_FIXTURES"
swift test "$@" 2>&1 | grep -vE '^\s*$|Compiling|Planning|should be located' > .build/test.log
grep -E 'error|✘|recorded an issue|Test run' .build/test.log | cut -c1-500 | head -40
