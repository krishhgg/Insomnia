#!/bin/bash
# Run TLC in a private directory so traces and state files never mix across runs.
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "$(dirname "$0")"/../../Tests/RecoveryModel/SleepRecovery.{tla,cfg} "$work/"

# Stay on 1.7.4. Upstream replaces the v1.8.0 jar on every push to master,
# so its checksum changes under the same URL.
version=1.7.4
digest=936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88
if [[ -n ${TLA2TOOLS_JAR:-} ]]; then
  cp "$TLA2TOOLS_JAR" "$work/tla2tools.jar"
else
  curl -fsSL --retry 3 --retry-all-errors --retry-max-time 150 \
    --connect-timeout 15 --max-time 90 -o "$work/tla2tools.jar" \
    "https://github.com/tlaplus/tlaplus/releases/download/v$version/tla2tools.jar"
fi
cd "$work"
echo "$digest  tla2tools.jar" | shasum -a 256 -c -
tlc=(java -XX:+UseParallelGC -Xmx256m -jar tla2tools.jar -workers 1)
"${tlc[@]}" -dump dot,actionlabels graph.dot SleepRecovery.tla

# Dropping PublishFailed from Next leaves all 21 states reachable. Check the
# transitions TLC actually explored, including those back to old states.
for action in AppCrashes DeadlinePasses DisableSleep CommandExits BackstopTakesLock \
              RestoreSleep RestoreExitsZero ClearJournal \
              RestoreFailed RestoreUnconfirmed PublishFailed; do
  if ! grep -Fq "label=\"$action\"" graph.dot; then
    echo "TLC never took $action in the locked model" >&2
    exit 1
  fi
done

# Expect TLC's invariant violation exit code and the specific property.
sed 's/ChildKeepsLock = TRUE/ChildKeepsLock = FALSE/' SleepRecovery.cfg > unlocked.cfg
status=0
"${tlc[@]}" -config unlocked.cfg SleepRecovery.tla > unlocked.log 2>&1 || status=$?
if [[ $status != 12 ]] || ! grep -Fq 'Invariant SleepHasOwner is violated' unlocked.log; then
  cat unlocked.log
  echo "Expected removing the child's lock to violate SleepHasOwner" >&2
  exit 1
fi
echo "Negative control passed. Without the child's lock, TLC found this violation:"
grep -E '^Error: Invariant|^State [0-9]' unlocked.log
