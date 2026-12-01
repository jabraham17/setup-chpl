#!/usr/bin/env bash
set -euo pipefail

test "$OUTPUT_CHPL" = "$(command -v chpl)"
test "$OUTPUT_CHPLDOC" = "$(command -v chpldoc)"
test "$OUTPUT_CHPLCHECK" = "$(command -v chplcheck)"
test "$OUTPUT_MASON" = "$(command -v mason)"
test "$OUTPUT_CHPL_HOME" = "$(chpl --print-chpl-home)"
test "$CHPL_TARGET_COMPILER" = "$EXPECTED_BACKEND"
chpl --version
chpl --print-chpl-settings
chpldoc --version
chplcheck --list-rules > /dev/null
mason --version

printf 'writeln(numLocales);\n' > "$RUNNER_TEMP/locales.chpl"
chpl "$RUNNER_TEMP/locales.chpl" -o "$RUNNER_TEMP/locales"
if [ "$EXPECTED_COMM" = gasnet-udp ]; then
  test "$CHPL_COMM" = gasnet
  test "$CHPL_COMM_SUBSTRATE" = udp
  result=$(GASNET_SPAWNFN=L GASNET_ROUTE_OUTPUT=0 GASNET_QUIET=Y \
    GASNET_MASTERIP=127.0.0.1 GASNET_WORKERIP=127.0.0.0 \
    CHPL_RT_OVERSUBSCRIBED=yes "$RUNNER_TEMP/locales" -nl 2)
  test "$result" = 2
else
  test "$CHPL_COMM" = none
  test "$("$RUNNER_TEMP/locales")" = 1
fi
