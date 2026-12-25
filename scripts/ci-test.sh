#!/bin/bash
# Runs the already-built release tests with a watchdog. The tests are taken to hang when none has
# started or finished for PHOTON_TEST_QUIET seconds (default 330: a test's own process ends itself
# after 300), or when they're still going after PHOTON_TEST_LIMIT seconds (default 1500). It then
# prints the failures so far, the tests that haven't finished, every process and where every thread
# is, and fails, instead of sitting there until the job's own time limit.
set -uo pipefail
limit="${PHOTON_TEST_LIMIT:-1500}"
quiet="${PHOTON_TEST_QUIET:-330}"
log="$(mktemp)"
# One of Swift concurrency's workers (one per core) stays free: AVFoundation hands a clip's frames over on them,
# and tests that wait for one in all three of GitHub's stopped everything.
cores="$(sysctl -n hw.activecpu)"
export SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH="${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH:-$(( cores > 2 ? cores - 1 : 1 ))}"

# Names of the tests that started and never passed, failed or were skipped.
unfinished() {
  comm -23 \
    <(grep -aoE 'Test .* started\.$' "$log" | sed -E 's/^Test (.*) started\.$/\1/' | sort -u) \
    <(grep -aoE 'Test .* (passed|failed) after' "$log" | sed -E 's/^Test (.*) (passed|failed) after$/\1/' | sort -u) \
    | grep -v '^run$'
}

swift test -c release -Xswiftc -enable-testing --skip-build >"$log" 2>&1 &
runner=$!
start=$SECONDS
size=0
moved=$SECONDS
while kill -0 "$runner" 2>/dev/null; do
  now="$(stat -f %z "$log")"
  if [[ "$now" != "$size" ]]; then size="$now"; moved=$SECONDS; fi
  why=""
  if (( SECONDS - moved >= quiet )); then why="The tests hung: none started or finished for ${quiet} s"
  elif (( SECONDS - start >= limit )); then why="The tests took too long: still running after ${limit} s"; fi
  if [[ -n "$why" ]]; then
    echo "::error::$why"
    echo "Finished tests: $(grep -acE 'Test .* (passed|failed) after' "$log")"
    grep -aE 'recorded an issue|failed after|↳' "$log"
    echo "===== not finished"
    unfinished
    echo "===== processes"
    ps -axo pid,ppid,stat,etime,time,command -r | cut -c1-160 | head -40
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
done
wait "$runner"
status=$?
grep -aE 'recorded an issue|failed after|↳|skipped|Test run with|error:' "$log" || tail -50 "$log"
exit $status
