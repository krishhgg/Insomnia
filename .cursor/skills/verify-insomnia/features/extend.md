# Add time

## Sub-features

Extend the running session once. If the recovery agent refuses, keep the old
deadline and let the user retry.

## How to get to it (user POV)

[Start a session](start.md) first. Allow enough time to finish before expiry.

- In Pills, click the open eye or the visible countdown, then press `m`, `1`,
  Return. In Compact, open the panel and click its countdown first.
- In Minimal, click the eye once to add the configured length.
- In Popover, choose the 30-minute or one-hour button, or enter a duration in
  Custom and choose Extend.

## Driving it with XCTest

Run [menu.sh](../SKILL.md#drive). In the Minimal case in `MenuClickEventTests`,
the second click must keep `startedAt`, advance the stored `endsAt` by 60
seconds, record `extensions == [60]` and reschedule the deadline to match.

`HoldToEndEventTests` counts separate eye and countdown taps in Pills.
`OneClickStartTests` checks that clicking during a session opens the controls
without changing the session in Pills, Compact and Popover. Compact hides
its fields while waiting. `CompactModeTests` checks the 30-minute draft
stays in memory until confirmation, then clears.

`ReconcileTests.testExtendKeepsOldDeadlineWhenBackstopCannotBeConfirmed`
compares the session in memory, on disk and on the timer. Look for the
refusal in the Minimal menu and the retained draft in Compact in their
respective mode tests. In `PopoverStyleTests` a refused 30-minute button
request crosses a switch to Compact. The retry must add exactly 1,800 seconds.

## Gotchas

A projected countdown can move before confirmation. The timer can also
expire during entry. Use the same session and stay below the duration cap
when checking an exact delta. A hold that opens the pills fails the end check
even if adding time works.
