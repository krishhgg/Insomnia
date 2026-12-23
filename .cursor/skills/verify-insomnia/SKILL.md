---
name: verify-insomnia
description: Verify Insomnia's macOS menu bar when changing session start, add time, hold to end, End session or failure recovery. Run focused AppKit tests and distinguish their evidence from a live guest run.
---

# Verify Insomnia's menu bar

Use the [feature map](features/README.md) for Pills, Compact, Minimal and
Popover. The local check runs XCTest against this checkout. It never opens
an installed app, posts system input or invokes a real power helper.

## Doctor

Use a trusted checkout, macOS 26 or later and Xcode with Swift 6.2 or later.
Use an idle GUI login reserved for testing. AppKit can show temporary status
items and panels and take keyboard focus. Do not run alongside another UI
drive or while someone is using the desktop.

From the repository root, run this read-only check before the first run and
after a surprise.

```sh
.cursor/skills/verify-insomnia/scripts/menu.sh doctor
```

Check the revision, working tree, macOS build, Xcode and Swift versions.
Stop on an error, an unexpected checkout or a missing GUI login. A dirty
tree gives local evidence only. "Ready to build" checks prerequisites.
Only the tests can establish whether AppKit works in this login.

## Launch

The [helper](scripts/menu.sh) repeats doctor, builds with two jobs and
starts a fresh test process. The bundle's `InsomniaTestHome` constructor
sets a disposable `INSOMNIA_HOME` before discovery. Each session harness uses
a temporary store and injects power, recovery agent and other system services.
No installation, credentials, Accessibility permission or running app is needed.

## Drive

```sh
.cursor/skills/verify-insomnia/scripts/menu.sh run
```

One serial run covers the map. Watch for the selected XCTest cases and the
three Minimal readings. That test dispatches mouse events to the controller's
SwiftUI view in an offscreen window. It supplies the pointer and button state
and models macOS 27's immediate mouse-up. It reads back the session and
journal after actions. Other tests count gesture callbacks, call controller
methods, or dispatch an AppKit menu selector. These are separate observations.

## Evidence

Use the unique `.build/verify-insomnia.*` directory printed by this run.

- `doctor.log` identifies the source and toolchain. `cases.txt` names the
  required cases. `tests.log` records build output, individual results and
  the Minimal readings.
- Require exit zero and `result.txt`. The helper writes it only after Swift
  succeeds and every named case has an XCTest pass line. A missing, skipped
  or renamed case, changed output format or interrupted run needs investigation.
  Preserve the log and report the first failure or missing prerequisite.
- Report the revision, dirty state, OS build, cases run and limitations.
  A simulated OS version tests a routing branch. Report only the actual host
  OS as run. The test process cannot prove WindowServer delivery to the menu
  bar, real focus, launchd, sleep settings or hardware behavior.

## Cleanup

Wait for the command to exit. XCTest closes its windows on process exit.
The Minimal case checks its temporary home was removed. The bundle removes
its own process home on normal exit. SwiftPM keeps its build cache. On a hang,
interrupt only this foreground job. Check for a surviving test runner belonging
to this checkout and record any leftover scratch path. Never kill by name or
delete another run's files. Start a fresh run after resolving the cause.

After teardown, reopen this run's logs and check the result against the case
list. Keep failed attempts separate. Copy evidence out before cleaning
`.build` or removing the checkout. Redact personal paths before sharing.

## Remaining live check in a disposable VM

This manual route needs separate verification. Use only a dedicated, isolated,
disposable macOS guest with a fresh GUI account and Xcode. Never use the host,
a personal session, a CI base image or a runner. If unavailable, report the
live check blocked. Keep macOS 26 and 27 results separate.

1. Inside the guest, confirm `sysctl -n hw.model` starts with `VirtualMac`.
   Require an empty Insomnia install and data location, no running copy or
   loaded `com.insomnia.backstop`, `SleepDisabled` at 0 in `pmset -g` and
   existing passwordless permission for the app's power commands. Stop if
   any check fails. A custom home alone cannot isolate power or launchd.
2. Record the clean revision and `sw_vers`. In the guest only, build with
   `scripts/build-app.sh --output "$HOME/Applications"` and open the resulting
   Insomnia.app. Use the standard guest paths so the agent sees the same
   journal. Match the running executable, the new `launched, version` log line
   and an eye that opens the Pills controls.
3. Record the actions and cropped UI before and after each [mapped step](features/README.md).
   In Pills start one minute, add one, then tap the ring briefly. The deadline
   should stay put. Hold the ring for one second. The pills must stay closed.
   Repeat on fresh sessions for End session and timer expiry.
   Check `~/Library/Application Support/Insomnia/{session,state}.json`,
   `~/Library/Logs/Insomnia/insomnia.log`, `pmset -g` and
   `launchctl print gui/$(id -u)/com.insomnia.backstop`. Verify the agent and
   sleep hold. Match the saved span and deadline increase to the lengths
   chosen on each route (60 seconds each in this Pills example). Expect one
   extension and the same `startedAt`. Check for `session end (user)` or
   `session end (timer)`, `sleep restored`, no session file, no outstanding
   restore and the original power reading.
4. On failure capture the warning, journal and readings before cleanup.
   Quit only this build and check its exit and restoration. If either fails,
   preserve the guest for diagnosis. Export and verify the evidence outside
   the guest before discarding it. A VM cannot satisfy the supervised
   [real-Mac checks](../../../CONTRIBUTING.md#real-mac-evidence).

## Maintenance

Use `/maintain-verification-skill` when controls or test names change.
Compare every map entry with `StatusItemController`, `StatusRootView`,
`StatusMenu` and the relevant tests. Check the index against its siblings,
rerun the command and record any live paths still blocked.
