#!/bin/bash
# Runs the already-built release tests with a watchdog. If they haven't finished after
# PHOTON_TEST_LIMIT seconds (default 360; they take well under a minute), it prints where every
# thread is stuck and fails, instead of sitting there until the job's own time limit.
set -uo pipefail
limit="${PHOTON_TEST_LIMIT:-360}"
log="$(mktemp)"

swift test -c release -Xswiftc -enable-testing --skip-build >"$log" 2>&1 &
runner=$!
waited=0
while kill -0 "$runner" 2>/dev/null; do
  if (( waited >= limit )); then
    echo "::error::The tests hung: still running after ${limit} s"
    echo "Finished tests: $(grep -acE 'Test .* (passed|failed) after' "$log")"
    vm_stat | head -5
    for pid in $(pgrep -f 'swiftpm-testing-helper|PhotonPackageTests'); do
      echo "===== threads of $pid: $(ps -o command= -p "$pid" | cut -c1-120)"
      sample "$pid" 3 -mayDie -file "$log.$pid" >/dev/null 2>&1 || sudo -n sample "$pid" 3 -file "$log.$pid" >/dev/null 2>&1
      sed -n '/^Call graph/,/^Total number/p' "$log.$pid" 2>/dev/null | cut -c1-220 | head -1500
    done
    pkill -9 -f 'swiftpm-testing-helper|PhotonPackageTests'
    kill -9 "$runner" 2>/dev/null
    exit 1
  fi
  sleep 5
  waited=$((waited + 5))
done
wait "$runner"
status=$?
grep -aE 'recorded an issue|failed after|skipped|Test run with|error:' "$log" || tail -50 "$log"
exit $status
