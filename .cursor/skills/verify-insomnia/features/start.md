# Start a timed session

## Sub-features

Choose a length, wait for confirmation and retry a refused start.

## How to get to it (user POV)

Choose the style in Settings > General > Menu bar. Start with no session and
"Start a session with one click" off.

- In Pills, click the eye. In Compact, click the eye to open the panel.
  Check for a saved Compact draft first. With empty fields, press `m`, `1`,
  Return for one minute or just Return for the default length.
- In Minimal, click the eye for the default length. The arc shows time left.
- In Popover, click the item. A time button starts immediately. For another
  length, choose Custom, enter a duration and choose Start. Right-click and
  Control-click also open the popover.
- With one-click start on, a plain click on the idle item starts the default
  length in Pills, Compact and closed Popover. Option-click opens the controls.
  Minimal always uses its preset.

## Driving it with XCTest

Run [menu.sh](../SKILL.md#drive) and inspect these results.

- `MenuClickEventTests.testMinimalClicksStartAndExtendThenAHoldRestoresSleep`
  sends the first click to the controller's hosted eye. Check the recorded
  60-second span and the temporary journal's `sleepDisabledByUs` flag.
- `OneClickStartTests` calls controller handlers with the switch on and off.
  Check that the override opens controls without arming the recovery agent.
  `CompactInputTests` compares key handling in both pill editors.
  `CompactModeTests` checks that a second submit while waiting starts nothing
  extra. `PopoverStyleTests` commits a two-hour draft and switches to Pills
  before confirmation. One start must survive the switch.
- On a fake backstop refusal, `ReconcileTests` expects no session file, a clean
  journal and no sleep command. `OneClickStartTests` checks the error in each
  affected style. `MinimalModeTests` checks the menu warning and a successful
  retry after the failure clears.

## Gotchas

The eye can open and both files can appear before the recovery agent is
ready. In a guest, verify focus before typing. Require the new `session
started until` log entry, the saved duration, journal ownership and
`SleepDisabled 1`. The local test reads a fake sleep guard.
