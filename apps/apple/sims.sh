# Sourced by apps/apple/test and apps/apple/profile: leave the simulators as
# they were. At the start, note which simulators are already booted (yours,
# say, open in Simulator). On every way out (done, failed, Ctrl-C), stop our
# background jobs, shut down the simulators the script booted (named with
# sims_use), and delete the clones parallel testing made (xcodebuild's own
# "testing" device set, which only test runs use).

sims_booted_before=" $(xcrun simctl list devices booted -j 2>/dev/null | python3 -c 'import json, sys
print(" ".join(d["udid"] for ds in json.load(sys.stdin)["devices"].values() for d in ds))' 2>/dev/null) "
sims_used=()

# sims_use ID...: simulators this script boots (an id; a name is looked up).
sims_use() {
  local s
  for s in "$@"; do
    case "$s" in
      *-*-*-*-*) ;;
      *) s=$(xcrun simctl list devices available | grep -m1 -- "$s" | sed -n 's/.*(\([0-9A-F-]\{36\}\)).*/\1/p') ;;
    esac
    if [ -n "$s" ]; then sims_used+=("$s"); fi
  done
}

sims_cleanup() {
  local status=$?
  trap - EXIT INT TERM
  local jobs
  jobs=$(jobs -p)
  if [ -n "$jobs" ]; then kill $jobs 2>/dev/null || true; fi
  wait 2>/dev/null || true
  local s
  for s in ${sims_used[@]+"${sims_used[@]}"}; do
    case "$sims_booted_before" in
      *" $s "*) ;;  # was already up: leave it
      *) xcrun simctl shutdown "$s" > /dev/null 2>&1 ;;
    esac
  done
  xcrun simctl --set testing shutdown all > /dev/null 2>&1
  xcrun simctl --set testing delete all > /dev/null 2>&1
  printf '\033[0m'
  exit "$status"
}
trap sims_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
