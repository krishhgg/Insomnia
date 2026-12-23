---
name: verify-floor-decisions
description: Check Insomnia's session end and Low Power Mode decisions when changing battery floors, thermal rules, lid settings or their inputs.
---

# Verify floor decisions

If a battery or thermal rule ends the session, that must be the only action.
Otherwise, enable Low Power Mode only when a cause applies and
`lowPowerSetByUs` is false. Disable it only when all causes clear and
`lowPowerSetByUs` is true. A wrong decision can keep a session running on
a depleted battery or turn the mode off while the Mac is still hot.

Run this from the repo root on macOS with Xcode's Swift toolchain
(checked with Xcode 27.3, Swift 6.4.4).

```sh
swift test -j 2 --filter FloorDecisionTests
```

Confirm that `testEveryStandardFloorDecision` ran and passed. The XCTest in
`Tests/InsomniaTests/FloorDecisionTests.swift` checks the complete action
list, including its reason, for 11,235,328 calls to the real Swift function.

## Coverage

Last checked against product commit `3f474ff22e25d32d1789b0d23784551a225d5040`.

- `Sources/Insomnia/Core/FloorRules.swift` contains `FloorRules.evaluate`
  and its helper `lowPowerCause`. Derive expectations from `docs/spec.md`
  section 6. For simultaneous reasons, see `Tests/InsomniaTests/FloorRulesTests.swift`.
- `Sources/Insomnia/Model/Config.swift` defines `floorChoices` and
  `floorsAreOrdered`. The standard pickers in `Sources/Insomnia/UI/SettingsView.swift`
  allow 211 pairs in 5% steps. Zero disables the battery end. Otherwise
  the end floor must sit below the Low Power Mode floor.
- `Sources/Insomnia/System/PowerMonitor.swift` defines `BatteryStatus`.
  Check 0% through 100%, no battery and one or two missed reads.
  `readCountingMisses` caps the count at two.
- Cross all four thermal states with both values of charging, lid closed,
  heat history, Low Power Mode ownership, thermal rules, hold until nominal
  and Low Power Mode on lid close.

The test supplies each input independently. It excludes off-step settings,
how the driver builds history, event scheduling and hardware behavior.

## Keep the check in sync

1. Compare the files above with the recorded commit. If an input or rule
   changed, check the specification and the reason for the change before
   updating the bounds, counts or expectations.
2. On failure, replay the first printed input against section 6 and the
   tie breaks. Report a product mismatch with the expected and actual
   actions. Correct a stale test only when the contract or inputs warrant it.
3. In a disposable copy, change `p < config.endFloor` to `p <= config.endFloor`
   in `evaluate`. Rerun the command. The first input has both floors off,
   a 0% reading, nominal heat and all switches off. It needs no action,
   but the mutation ends the session for `batteryFloor`.
   Discard the mutation and confirm the same test passes.
4. Advance the recorded commit only after checking that the test describes
   that revision and rerunning it. Use pstack's
   `/maintain-formal-verification-skill` for changes that skipped this check.
