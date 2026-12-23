---
name: verify-sleep-recovery
description: Check crash recovery when changing session start, the recovery lock, privileged command launch, the sleep journal or backstop.sh.
---

# Verify sleep recovery

While this start has disabled sleep, `state.json` must still say
`sleepDisabledByUs: true`. Otherwise a late command can leave the Mac awake
after the backstop has cleared the only record that it needs to undo the change.

## Run both checks

From the repo root, with Java 21 on PATH, run the same command as the
**Check sleep recovery model** job in CI.

```sh
.github/scripts/check-sleep-recovery.sh
```

The script downloads TLA+ tools v1.8.0 with curl. For offline use, set
`TLA2TOOLS_JAR` to a local copy of that release's `tla2tools.jar`. The script
checks the SHA-256 with `shasum` either way and runs TLC in a temporary directory.

On macOS 26 or later with Swift 6.2 or later, also run the lock tests.
Both macOS CI jobs run them in the full suite.

```sh
swift test --jobs 2 --filter PrivilegedCommandLockTests
```

Check that `testPendingDisableKeepsTheLockThroughACrash` ran and passed.
It calls the real `PmsetSleepGuard` with a private script in place of sudo.
The script receives `disablesleep 1` and ignores SIGTERM. The test closes
the app's lock handle to simulate a crash, checks that another holder cannot
take the lock, then lets the child exit and checks that the lock is free.
It never runs pmset.

## Read the result

Use pstack's `/statechart` to read each TLC result for
`Tests/RecoveryModel/SleepRecovery.tla` and its adjacent config.

- With `ChildKeepsLock = TRUE`, expect 21 distinct states, an empty queue and
  no error. Inspect the chart for retries before and after the restore and
  on publication failure. Losing retry edges can leave the state count
  unchanged. The script checks for each action in the graph.
- The script reruns with `ChildKeepsLock = FALSE` in a copy of the config.
  Only this run should report `Invariant SleepHasOwner is violated` and exit
  12. The script itself exits zero when both results match.
  In the shortest failure, the app crashes and the deadline passes. The
  backstop takes the lock and allows sleep. The original child then disables
  sleep. The restore reports success and the backstop clears the journal.
- If the normal run fails, replay the trace against the code below. Report
  a possible product bug if every step can happen. If a step is impossible,
  correct the model and rerun. A tool error, missing action or unexpected
  control result leaves the check inconclusive.

To keep the graph and full trace, set `TLA2TOOLS_JAR` to the absolute path
of the jar verified above. Run this from the repo root in Bash. The final
command should exit 12. Read `graph.dot` and `unlocked.log` in the printed
directory.

```bash
(
set -eu
work=$(mktemp -d)
cp Tests/RecoveryModel/SleepRecovery.{tla,cfg} "$work/"
cd "$work"
pwd
java -jar "$TLA2TOOLS_JAR" -workers 1 -dump dot,actionlabels graph.dot SleepRecovery.tla
sed 's/ChildKeepsLock = TRUE/ChildKeepsLock = FALSE/' SleepRecovery.cfg > unlocked.cfg
java -jar "$TLA2TOOLS_JAR" -workers 1 -config unlocked.cfg SleepRecovery.tla > unlocked.log 2>&1
)
```

## Coverage and assumptions

Last checked against `3f474ff22e25d32d1789b0d23784551a225d5040`.
Swift paths below are relative to `Sources/Insomnia/`.

| Model | Code to check |
| --- | --- |
| `Init` | In `Core/SessionManager.swift`, `exclusive` holds the lock. `performStart` saves the session, journals the claim, arms the agent and requests the disable in that order. `Store/Store.swift` publishes each file separately. The model starts after launch. |
| `DisableSleep`, `CommandExits` | `Core/SleepGuard.swift` routes `setSleepDisabled(true)` through `sudoPmset`. The command can exit without changing sleep, or change it before exit even if it fails. |
| `AppCrashes`, `ChildKeepsLock` | In `Core/RecoveryLock.swift`, `descriptorForChild` duplicates the lock descriptor. In `System/CancellableCommand.swift`, `run` passes it as stdin. `release` closes the app's descriptor without unlocking the child's copy. |
| `DeadlinePasses`, `BackstopTakesLock` | `scripts/backstop.sh` locks fd 9 on the same inode before reading `endsAt`. The model includes only polls that find an expired session after the crash. |
| `RestoreSleep`, `RestoreExitsZero`, `ClearJournal` | In the script, `run_bounded` runs `disablesleep 0`. Success sets `new_sleep=false`. Only the final rename over `state.json` publishes the clear. |
| `RestoreFailed`, `RestoreUnconfirmed`, `PublishFailed` | `run_bounded` can fail before or after the restore takes effect. A live command triggers `stop_transaction`. Even after success, publication can fail. Each case keeps the claim on disk. `RetryLater` returns to waiting after the previous holders exit. |

TLC checks every reachable ordering in this finite model of one start, one
crash and a single backstop retry loop. Sleep starts enabled. Assume readable
files, atomic renames, no other writers, a child that holds stdin until exit,
and a successful restore that takes effect before exit. The model excludes
relaunch, live app cleanup, other settings and power loss. It cannot prove
eventual recovery, actual sudo descriptor handling or macOS power behavior.

## Keep the model in sync

Use `/maintain-formal-verification-skill` after changes that skipped this
check. Read the commits and diff since the sync commit for the paths above,
including local edits. Search for moved code and new writers of
`sleepDisabledByUs` and `disablesleep`. Update the actions and tests for
changed behavior. Change the invariant only for a documented change in the
promise.

Run both checks. In a disposable copy, remove `holding: lock` from the
`runner.run` call in `sudoPmset`. The pending disable test must fail because
the lock becomes available while the child is alive. Restore the argument
and confirm it passes. Advance the sync commit only after confirming that
the model describes the code at that commit and the checks still catch the
broken variants.
