# End a session and check recovery

## Sub-features

End early with a hold or a menu action, wait for expiry, and distinguish
idle controls from a completed restore.

## How to get to it (user POV)

Start a session. Try each ending on a fresh session.

- Hold the end ring until it closes (0.6 seconds) beside the countdown in
  Pills, inside the Compact panel or inside the open Popover. In Minimal,
  hold the eye until the session ends. A short click there adds time.
- In Pills, Compact or Minimal, right-click or Control-click the item and
  choose End session above Settings. Compact also has a panel context menu.
  With the Pills countdown hidden, the ring is absent. Check Time left in
  the menu, also shown for an end-time display, Compact and Minimal.
- Let the timer expire without touching the item.

## Driving it with XCTest

Run [menu.sh](../SKILL.md#drive) and check each layer.

- `HoldToEndEventTests` delivers mouse events to hosted views. A centered
  down and immediate up with the injected pointer over the ring and button
  still down must fire one hold. An early release or slide away must cancel.
  With macOS 26 routing a center click stays on the countdown.
- `MenuClickEventTests` follows the Minimal hold through release to an idle
  controller, absent session, clean saved journal and restored fake sleep.
  `PopoverStyleTests` checks the hold action only works while the popover
  is still open. `CompactModeTests` checks the end action returns to idle.
- `MenuBarCountdownOptionTests` checks menu rows. `EndSessionMenuTests`
  dispatches the End session selector with `NSApp.sendAction`. Check that
  the item disappears, fake sleep and low power return to baseline, and
  another start works. Ending during a pending extension must clear its UI.
  `DeadlineTimerTests` separately waits for the timer to end a saved session.

## Gotchas

`testFailedMenuRestorationRetainsJournalAndShowsTheError` injects a failed
sleep restore. The manager goes inactive but the menu must warn and the
journal must retain ownership. A manager retry after clearing the fault must
clean the journal. Never erase the journal to get a clean result.

Menu dispatch alone leaves opening and tracking the live menu unverified,
including Compact's panel context menu. Popover has no right-click menu.
Neither Quit Insomnia nor timer expiry proves a hold succeeded.
