# Releasing

How a downloadable Insomnia build is made, what signs it, and how to verify
one. The Release workflow (`.github/workflows/release.yml`) does the work;
this page is the checklist around it.

## Channels

| | Stable | Nightly |
| --- | --- | --- |
| Made by | pushing a tag `v<version>` | the daily schedule (07:17 UTC), or a manual run with the nightly input, on `main` |
| Tag | `v<version>`, pushed by the maintainer | `nightly-<YYYYMMDD>-<first 12 hex digits of the commit>`, created by the workflow |
| Zip | `Insomnia-<version>-macos.zip` | `Insomnia-<version>-nightly-<YYYYMMDD>-<commit>-macos.zip` |
| Title | `Insomnia <version> (stable)` | `Insomnia nightly <YYYY-MM-DD> (<commit>)` |
| GitHub marks | Latest, not a prerelease | Pre-release, never Latest |
| Attestation source ref | `refs/tags/v<version>` | `refs/heads/main` |

Both channels run the same tests, build, package, checksum and attestation
steps; they differ only in how the run starts, the names and the release
flags. Nobody chooses a nightly: it is whatever `main` held when the run
started.

`v0.1.0` is an exception to this table. It was packaged by hand from the
app installed on the maintainer's Mac and published as the first stable
release; no workflow built it. Its zip is `Insomnia-0.1.0-macos-arm64.zip`
with `scripts/install.sh`, `scripts/uninstall.sh` and `scripts/backstop.sh`
from the `v0.1.0` tag, it has no attestation, and its release notes give its
own checksum and install commands. Version 0.1.0 belongs to that release,
so the next stable release needs a new version in `Resources/Info.plist`.

## What a release contains

`Insomnia-<version>-macos.zip` (or the nightly name above) holds one folder
with `Insomnia.app`, `install.sh` and `uninstall.sh`. `SHA256SUMS` lists the
zip's SHA-256. Both files are attached to the GitHub Release, and the zip
carries a GitHub build provenance attestation that names the repository, the
ref, the commit and the workflow run that produced it.

The binary is arm64 only, because the build job runs on an Apple Silicon
runner and no universal build is made. A release therefore runs on Apple
Silicon Macs only: the release notes and the README say so, and
`install.sh --app` stops on a Mac where `sysctl -n hw.optional.arm64` does not
read 1.

The bundle is the one `scripts/build-app.sh` makes: the release binary,
`Resources/Info.plist`, the icon, and `backstop.sh` sealed under
`Contents/Resources` before signing. `install.sh` runs the same script for
a source install, so a downloaded app and a source-built app have the same
bundle layout and are both ad-hoc signed. Their contents can still differ,
because a source build may use another checkout, toolchain or architecture,
or `INSOMNIA_LID_SIMULATION=1`. The workflow sets `INSOMNIA_LID_SIMULATION`
empty, so a release never carries the `simulate-lid.sh` watcher.

The two scripts sit at the zip's top level, so the folder above theirs is
wherever the user unpacked it. They never take scripts from the folder
above their own (`ReleaseWorkflowTests` checks the ones the Package step
copies), and they take sibling scripts only from a source checkout's
`scripts/` folder with `Package.swift` one level up. The zip's folder is not
one, so its `install.sh` needs `--app`, and its `uninstall.sh` runs only the
`backstop.sh` sealed in the installed app, after verifying the app. A
`build-app.sh` or `backstop.sh` added to the unpacked folder is not run.

## Cutting a stable release

1. Set `CFBundleShortVersionString` in `Resources/Info.plist` to the new
   version (and bump `CFBundleVersion`). Commit on main. `0.1.0` is taken
   (see Channels).
2. Test that commit before anything is published. Start a manual run on it
   (Actions, Release, Run workflow, with the nightly box left unticked),
   download the zip from the run's artifact, check it with
   `shasum -a 256 -c SHA256SUMS`, and install it with
   `./install.sh --allow-unverified-origin --app ./Insomnia.app` on a Mac you
   can afford to reinstall on. Then run the
   [real-Mac checks](#real-mac-checks-before-a-release), all but the
   release channel ones, and record the results in
   `docs/release-validation.md`. Fix anything that fails and start again
   from step 1.
3. Tag the tested commit `v<version>`, the same digits, and push the tag:

   ```bash
   git tag v0.2.0 <tested commit>
   git push origin v0.2.0
   ```

   The workflow refuses a tag whose digits differ from the plist.
4. Watch the run. It runs `swift test`, builds and ad-hoc signs the bundle,
   packages it, attests the zip and creates the GitHub Release, marked
   Latest, with notes that include the checksum and the verify commands.
   `gh release create` fails if the tag already has a release, so a rerun
   never replaces published assets.
5. Download the zip from the release and check it the way a user would (see
   below), then install it with the command in the release notes on a Mac
   you can afford to reinstall on. This is the stable release channel check;
   record its result with the others.

A manual run (Actions, Release, Run workflow) with the nightly box left
unticked builds and packages the chosen branch and uploads the zip and
`SHA256SUMS` as a workflow artifact. It does not attest or publish anything,
so it is the way to try the pipeline and to get the build that step 2
tests.

## Nightly prereleases

The schedule runs the workflow on `main` once a day. A first job, with
read-only access, lists the repository's `nightly-*` tags and releases:

- If a nightly tag already names the head of `main` and has a release,
  nothing is built. A day without new commits publishes nothing.
- If such a tag exists without a release, the run fails and builds nothing,
  until `main` moves on. That happens only when an earlier run created the
  tag and then failed to create the release: rerun that run's failed jobs
  (the nightly job finds its own tag on the same commit and goes on), or
  delete the tag.
- If a nightly tag with this commit's first 12 hex digits points at another
  commit, the run fails.
- Otherwise it picks the tag `nightly-<today, UTC>-<commit>` and the run
  goes on to test, build and package that commit.

The publishing job creates the tag through the API call that fails when the
ref exists, so it never moves a tag, then creates the release with
`--prerelease --latest=false`. Scheduled and manual runs on `main` share one
concurrency group, so two runs never publish the same commit at once.

To publish a nightly now, start a manual run on `main` with the nightly box
ticked. The same checks apply, and a run on any other branch fails before
it builds.

GitHub disables scheduled workflows in a public repository after 60 days
without repository activity; the Release workflow then has to be enabled
again under Actions. The tags are not protected by a repository rule, so
someone with write access could still move or delete one by hand.

## Signing

Releases on both channels are ad-hoc signed and not notarized.
`build-app.sh` signs with `codesign --sign -`, so the workflow uses no
secrets and no keychain, and the signature identifies only that build (its
cdhash). The stable label is about the channel, not the signature: macOS
blocks the first launch of any downloaded release until the user allows it
in System Settings > Privacy & Security.

## Verifying a download

```bash
shasum -a 256 -c SHA256SUMS
gh attestation verify <zip> -R krishhgg/Insomnia \
  --signer-workflow krishhgg/Insomnia/.github/workflows/release.yml \
  --source-ref <ref> --source-digest <commit>
```

`<ref>` is `refs/tags/v<version>` for a stable release and `refs/heads/main`
for a nightly; `<commit>` is the full commit the release was built from. The
release notes carry the command filled in.

The first line checks the zip against the checksum published with it. The
second asks GitHub for the attestation signed when the workflow ran and
checks that this zip is its subject, that the signing workflow is this
repository's `release.yml` (`--signer-workflow`; with `-R` alone any workflow
of the repository would do), that it ran for that ref (`--source-ref`), so a
nightly built from `main` does not pass for a stable tag, and that it built
that commit (`--source-digest`). Together they show the bytes are what the
Release workflow built from that commit. They do not show the code is safe;
the README's warnings apply to every build. `v0.1.0` has no attestation; only
the checksum in its release notes covers it.

The `install.sh --app` in a workflow-built zip then copies the bundle into
a private temporary directory and checks that copy before the password
prompt: it runs
`codesign --verify --strict --deep` and checks the bundle identifier and
version. It installs that copy, not the path it was given, so a bundle
replaced at that path while the prompt waits is never installed. The copy it
puts in `~/Applications` is checked once more against the requirement the
recovery agent pins.

What is verified: the checksum shows the zip was not altered after
`SHA256SUMS` was written; the attestation shows this repository's Release
workflow built this exact zip from that ref and commit; `install.sh --app`
shows the bundle inside is intact (signature and resource seal), has the
expected identifier and a version, and carries the sealed backstop. What is
not: `install.sh` cannot tell a bundle from this repository apart from one
anyone else signed with the same identifier, and it does not take any
signature, ad-hoc or not, as proof of where a bundle came from. So it
refuses to install without `--allow-unverified-origin`, the flag that says
you ran the two commands above yourself. The release notes carry that flag
in the install command.

## What is not automated

The workflow does not install anything anywhere. The real-Mac checks below
are run by hand after a real install, and their results go in
`docs/release-validation.md`. Nothing checks a nightly beyond the workflow's
`swift test`.

## Real-Mac checks before a release

Run these on a real Mac before each stable release, on a workflow build of
the commit the release will be tagged on (step 2 of
[Cutting a stable release](#cutting-a-stable-release)), and record the
results in `docs/release-validation.md` with the commit, the Mac, the macOS
version and the date. A passing `swift test`, a source review or a green CI
run is not a result.

Two kinds of check are exceptions. A release build leaves out the
`simulate-lid.sh` watcher, so run the simulated lid close/open check on a
source build of the same commit installed with
`INSOMNIA_LID_SIMULATION=1 ./scripts/install.sh`, and record that build
setting with its result. The release channel checks need a published
release, so the stable one runs at step 5, after the tag push, and the
nightly one after a nightly run publishes.

Run them under supervision and never at the cost of active work. Use a
stable, ventilated surface, not an enclosure. Do not overheat a Mac on
purpose to check thermal handling; try injected thermal events first.

`swift test` covers the same paths with fakes. Launchd sequencing uses a
fake command runner. PackagingTests run the agent's verify-then-exec command
line against a scratch ad-hoc bundle with the real codesign: an intact
bundle runs its sealed script, and an edited script or another build's
requirement is refused and logged. Installer tests redirect every app,
LaunchAgent, sudoers and command target into a temporary folder. The checks
below cover what only a real Mac shows.

### Menu bar styles

Settings > General opens with the Menu bar picker: Pills (the default), Compact, Minimal and Popover. Run each style's checks on macOS 26 and on macOS 27, on a light and a dark menu bar, and once with Reduce Motion on. For the focus checks, put the cursor in a text field of another app first, and do not send Return to a chat or terminal as a test. For the display sleep checks, start a session of at least 10 minutes, let every display sleep for two minutes, then wake one.

- Settings. The picker shows one line under it on what the chosen style does. The next row is "Start a session with one click", off, with one line on what a click does with it on and off; with Minimal it is greyed out and says it does nothing there. With Pills, Compact or Popover the row after it is the Default session length menu; with Minimal it is a text field that takes values such as 1d 2h 30m. "Play a sound when you start or end a session" is off. Quit, set `menuBarMode` in config.json to a value this build does not know (for example `standard`), and relaunch. The app opens in Pills and every other setting is unchanged.
- Pills, start and extend. Click the eye; the pills open on the Default field from Settings. Type a duration and press Return. The eye opens at once, the countdown appears, and the end ring follows confirmation. Click the countdown, type more time and press Return; the countdown moves out at once. The digits change once a second in one step, with no rolling or sliding. The eye moves smoothly as the pills fold and unfold to its right, and pill spacing, stagger and selection feedback are unchanged.
- Pills, end by hold. Hold the ring for 0.6 s; the session ends with SleepDisabled 0. A click on the ring, a press released before the ring closes, and a slide off the ring before it closes each end nothing. On macOS 27 these behave the same, and the countdown and the eye still take their own clicks.
- Pills, focus. Type digits, Tab, Backspace and Esc: only Insomnia changes, and Esc returns focus to the other app (see the focus check under Sessions and recovery).
- Pills, display sleep. After the wake the countdown is right at once and keeps counting.
- Compact, start and pending cancel. Only the eye is in the bar in every state. Click it; the panel opens under the icon on the Default field from Settings (set it to Minutes to check). Type a duration and press Return. The countdown and the end ring show at once. Start again and hold the ring before the start confirms; no session appears. With injected waits before the start, during recovery-agent arming and during the sleep change, cancel and check that no late session appears; once a sleep change has begun, restoration finishes before another start can be sent. Cancel during an extension too.
- Compact, extend. Click the countdown in the panel; the pills open on the Default field. Type more time and press Return; the countdown moves out. A draft with digits keeps its focus when the panel closes and opens again, and reopening still takes typing with no text cursor or selection. The countdown in the panel changes in one step.
- Compact, end by hold. Hold the ring in the panel for 0.6 s to end the session. A click, a press released before the ring closes and a slide off it each end nothing. If the app is too busy to check the hold before the release arrives, the hold ends nothing and the user holds again: a hold that does nothing is not a failure, a click that ends a session is.
- Compact, an end from elsewhere. Open the panel and let a 1-minute session run out. While sleep is restored the panel shows Ending… with the countdown and ring disabled and takes no digits. Then it shows the pills, `pmset -g` reads SleepDisabled 0, and a typed length and Return start a session. Repeat with `Insomnia --session end` from Terminal.
- Compact, focus. Open the panel and type digits, Tab and Backspace: only the panel changes. Esc closes it and focus returns to the other app; so does a second click on the eye. Click into another app; the panel closes and that app keeps focus. Open Settings from the right-click menu; Settings gets focus and the panel closes. With the panel open, right-click the eye; the menu takes the keyboard, and after it closes focus returns to the other app.
- Compact, display sleep. Leave the panel open through the sleep. After the wake its countdown is right at once.
- Minimal, start and pending cancel. Set the Default session length to 10m. Click the eye; the full arc appears at once, the item never widens and no panel opens. Starting and ending move the eye and the arc together in one 0.32 s transition, and the arc keeps its last amount while it leaves; with Reduce Motion they crossfade. Start again and hold the eye before the start confirms; no session appears. Repeat with the injected waits from the Compact check.
- Minimal, extend. Click the eye during a session; it adds the default length, and the arc grows in one short animation. While a session runs the arc moves about every 6 s for a 10 minute session, in steps with no sweep. Set the countdown to End time in Settings; the arc still drains.
- Minimal, end by hold. Hold the eye for 0.6 s; the session ends and the release adds no time. A click adds time and never ends the session. If the app is too busy to check the hold before the release arrives, the press ends nothing and adds no time, whether it was a hold or a click; press again. A press that does nothing is not a failure, a click that ends a session is. A press released just before 0.6 s and a slide of more than 12 points before 0.6 s each end nothing, on macOS 26 and on macOS 27. Check drag-away cancellation, VoiceOver's End session action, and right-click and Control-click.
- Minimal, display sleep. After the wake the arc shows the right amount at once and keeps moving.
- One-click end. With "End a session with one click" on, a click on the ring in Pills, Compact and Popover ends the session with SleepDisabled 0, and pressing the ring, dragging off it and letting go ends nothing. With it off the hold checks here apply.
- The eye as an on and off button. Turn on "Start a session with one click" and "End a session by clicking the eye". In Pills and Compact a click starts the default length with SleepDisabled 1 and the next click ends it with SleepDisabled 0; a double-click only starts; Option-click during a session opens the fields to add time.
- Keyboard shortcut. From another app, Control-Option-Command-I starts the default length, and again ends it. With the switch off it does nothing.
- Start speed and the first sleep check. A start opens the eye well under a second after the click. Run `sudo pmset -a disablesleep 0` within 5 s of a start: the app sets it again or shows the sleep warning.
- Appearance. With the Dock window open, click the sun and moon switch in the sidebar, and choose System, Light and Dark in General: the window changes at once and keeps the choice after a relaunch, and the menu bar item does not change.
- Popover, open and close. Idle, the bar shows only the closed eye. A left click, a right click and a Control-click on it each open the popover under the icon, and the same click again closes it; quick clicks never leave it out of step, and no right-click menu appears in this style. Esc, a click outside, switching apps and switching Spaces each close it. Open Settings from the popover; Settings opens and the popover closes.
- Popover, start. From a chip: click 1h. The session starts at once with SleepDisabled 1, the eye opens with "1h" or "59m" beside it, and the popover stays open on the running session with "Awake until …, … left" in the header. End it, then click Custom: the Days, Hours and Minutes fields come out with the cursor in Hours. Type 1 in Hours and press Return; the session starts the same way and the fields go away. Type 24 in Hours: the field gets a red border and Start stays grey. With a start refused (on the Mac from the sleep guard read back check under Sessions and recovery, where SleepDisabled is set back to 0), the reason shows under the fields in orange, the value stays in them, and both are still there after closing and reopening the popover.
- Popover, extend. During a session click +30m; the bar's countdown and the header move out by 30 minutes at once. Click Custom, type 15 in Minutes and press Return or Extend; the countdown moves out again and the popover stays open.
- Popover, end by hold. Hold the ring in the popover for 0.6 s; the session ends with SleepDisabled 0 and the eye closes. A click on the ring, a press released before the ring closes and a slide of more than 12 points off it before it closes each end nothing. If the app is too busy to check the hold before the release arrives, the hold ends nothing and the user holds again: a hold that does nothing is not a failure, a click that ends a session is. Check on macOS 26 and on macOS 27.
- Popover, a click outside during a hold. Start holding the ring, and before it closes, right-click outside the popover or press Command-Tab. The popover closes, the hold stops with it, and the session keeps running. Reopen the popover; the ring is back at rest.
- Popover, focus. Click the eye; the popover takes the keyboard. Click Custom and type digits, Tab and Backspace: only the popover's fields change. Esc closes it and focus returns to the other app; so do a second click on the eye and a click on another menu bar item, such as the clock. Open it again and click into another app; the popover closes and that app keeps focus.
- Popover, countdown. With a session of about 2 hours the bar shows "1h 59m" beside the eye and changes once a minute, never each second; the item changes width at most once a minute and never while the popover opens or closes. Set the countdown to End time in Settings; the bar shows the end time and does not change. Turn "Show the countdown in the menu bar" off; the bar shows the eye alone and VoiceOver on the item still reads "Awake, … left" (or "Awake, ends at …").
- Popover, display sleep. Leave the popover open through the sleep. After the wake the bar's countdown and the popover's header are right at once and keep counting.
- Popover, battery row. On battery the power row reads like "48% · 5.6 W · 2:32 left", and "Calculating…" for a while after unplugging. Plugged in and charging it reads like "54% · Charging 27 W · 1:10 to full"; at the charge limit "80% · On power adapter"; plugged in but draining under load "62% · On power adapter · 5.6 W". Each opening reads the battery again. The other styles' right-click menu keeps its line with the charge and the watts and no time.
- Popover, sleep check. Start a session and check `pmset -g` reads SleepDisabled 1. In Terminal run `sudo pmset -a disablesleep 0`, standing in for another tool that sets the bit back. Within about 35 s (the next 30 s check, then the 5 s read back) `pmset -g` reads SleepDisabled 1 again and insomnia.log says "sleep check: SleepDisabled set again"; the popover shows no warning. End the session; SleepDisabled reads 0 and is still 0 a minute later. Repeat on a Mac where a root LaunchDaemon loops `pmset -a disablesleep 0`: one "Sleep is back on" notification posts, the popover shows "Sleep is not held" while the session runs, the log shows a try every 30 s, and ending the session still works. Run the first part once in Pills too; the check runs in every style.
- Time left in the menu. In Compact and Minimal the right-click menu shows a Time left line while a session runs. In Pills it shows one only with the countdown off or set to End time. Popover has no right-click menu; its header always shows the time left.
- Style change during a session. Switch Pills, Compact, Minimal, Popover and back to Pills while idle, while typing, while a start is pending, during an extension or a restoration and while a session runs, with a menu-bar manager such as Thaw enabled. The session is never lost or restarted, no start is queued that nobody asked for, the same icon stays in its saved place, no extra item appears, an open Compact panel or popover closes, unfinished input survives, and the Pills folding and Minimal eye and arc transitions stay intact. After switching away from Popover a left click works the new style and a right click opens the menu again. Relaunch with each style saved; the eye shows on each display.
- Compact panel geometry. The arrowless panel uses native popover material and a window shadow. Its left edge aligns with the status button and its top sits 2 points below the menu bar; both stay put during resize unless a display edge forces a shift. It shrinks for the countdown and grows for the pills or an error with the inline folding duration. Reduce Motion removes the resize.
- Right-click and Control-click menus in Pills, Compact and Minimal open beneath the icon without an extra vertical gap, including on another display and near a screen edge. Width follows the longest status or action row without an unnecessary shortcut-column allowance on read-only rows. Menus retain all recovery warnings and per-output audio actions, ask before quitting a browser to relaunch it, and put Wi-Fi on its own status row. Settings and Quit retain their shortcuts.
- One-click start off. With "Start a session with one click" off (the default), every check above behaves as written: a click on the idle eye opens the pills, the panel or the popover and starts nothing.
- One-click start on, in Pills, Compact and Popover. Turn the switch on and set the Default session length to 10m. In each style a click on the idle eye starts a 10 minute session with SleepDisabled 1, and nothing opens. Option-click on the idle eye opens the pills, the panel or the popover instead, and a typed length starts there. In Popover a right-click and a Control-click open the popover. In Pills and Compact a right-click and a Control-click open the menu and start nothing, and a click that closes the menu starts nothing either. During the session a click opens the extension (Pills), the panel (Compact) or the popover and never ends the session. Click again while the start is pending and while an end restores: nothing more is asked for. Check on macOS 26 and on macOS 27. With VoiceOver on, press the idle eye with VO-Space and note whether it starts a session or opens the controls.
- One-click start in Minimal. Choose Minimal: the switch is greyed out and its line says it does nothing in Minimal. Turn it on in Pills, then choose Minimal again: a click adds the default length and a hold ends the session, as in the Minimal checks above.
- One-click start refused. With the switch on, make a start fail (the sleep guard read back check under Sessions and recovery). In Pills the pills reopen with the error and the default length in the fields, in Compact the panel opens with the error and the default length, and in Popover the popover opens with the reason under the time buttons, each without another click. In Pills and Compact, Return retries the same length. In Compact, Option-click, type 2 in Hours, close the panel and click the eye: the refused start opens the panel on the default length, not the 2 hours. In Popover, type 2 in Custom's Hours, close the popover and click the eye: the refused start opens it on the time buttons, and Custom shows empty fields.
- Sounds off. With "Play a sound when you start or end a session" off (the default), a start and an end in each style make no sound.
- Sounds on. Turn the switch on. A start from the menu bar plays one short rising tone, and an end by the hold or by the menu's End session plays one falling tone. `--session start 120` and `--session end` from Terminal make no sound. With the lid closed on an external display, a start and an end from the menu bar make no sound.
- An automatic end with sounds on. With the switch on, let a 1 minute session run out, quit Insomnia during a session, and force-quit it during a session and open it again after the deadline. None of these makes a sound.

### Sessions and recovery

- With a text field focused in another app, open the duration pills and type digits, Tab, Backspace and Esc: only Insomnia changes, and Esc returns focus to the previous app. Repeat for extending a session and after a refused start. Switching apps closes the pills without taking focus back. Clicking an already-open Settings window keeps keyboard focus in Settings; opening Settings/Quit closes the pills and gives the menu its own keyboard input. Repeat on another display/Space. Do not send Enter to a chat or terminal as a test.

- With SIP enabled, Login Items & Extensions lists the recovery agent as Insomnia with its app icon after an upgrade from the shell-based agent and after login; `launchctl print gui/$(id -u)/com.insomnia.backstop` starts `Insomnia --backstop` and records exit code 0 without opening the menu bar app. Ad-hoc builds may still say "Item from unidentified developer". Do not reset the background task database to clear a cached shell entry. With SIP disabled the agent is the shell verifier, and the row reads `sh` with a generic icon.
- With SIP enabled, test the native plist's `SpawnConstraint` on a disposable agent: the pinned ad-hoc executable runs, but a different ad-hoc executable that only writes a marker (and performs no verification) must leave no marker and report `OS_REASON_CODESIGNING`. The same replacement without the constraint must run as a control. Restore an older Insomnia binary under the native plist and confirm that no GUI starts. Keep the full-bundle verification tests for edited scripts too.
- Capture the native agent's `launchctl print` output, including `properties`, before and after a second `arm()` on the same build. Confirm the second call does not bootout/bootstrap the job, reset its run count or post another background-item notification. Preserve the raw output in the head's validation report; unit-test captures from disposable jobs do not replace the installed-agent check.
- On a separately approved test machine already configured with SIP disabled, confirm installation and a later session use the external shell verifier. A registered native job must be replaced on the next `arm()` after a SIP change. Do not change a contributor's SIP settings for an automated test; unknown and failed status reads are also covered by injected tests.
- Measure idle recovery launch cost against the external shell with the same temporary clean journal; record warm-run timings, since the native entry point loads the app's linked frameworks every minute.
- Normal end, deadline expiry, and repeated Quit restore live power state
- `Insomnia --session start 120` from Terminal while the app runs: the menu bar counts the session down and `pmset -g` reads SleepDisabled 1, `--session extend 60` moves the countdown out, and hold-to-end and `--session end` each end the session with SleepDisabled 0; with the app quit, the command prints that Insomnia is not running, and the next launch starts nothing
- Sleep guard read back: on a Mac where another process sets SleepDisabled back to 0 about 2 s after `pmset -a disablesleep 1` (for example a root LaunchDaemon that loops `pmset -a disablesleep 0`), Start fails after about 5 s with "SleepDisabled read 0 again" and no session runs; on a Mac where the bit holds, the session starts about 5 s after Start and `pmset -g` reads SleepDisabled 1
- Force-quit followed by launchd deadline recovery and retry after failure
- The recovery agent between sessions (no session.json, the clean journal a finished session leaves): `launchctl print gui/$(id -u)/com.insomnia.backstop` counts a run each minute with last exit code 0, the backstop writes nothing to insomnia.log and state.json is unchanged; a force-quit in the next session is still recovered at the deadline
- Unreadable session.json moved aside by the app at launch and by the agent, then uninstall with and without --purge
- session.json without read permission during a session: the agent restores sleep within a minute and renames the file to `session.json.unreadable-<time>`, or the app does both at launch and notifies; after fixing the copy's permissions, a relaunch does not resume the session
- Reboot/login with active or dirty journals
- Backstop resuming a frozen test process through the installed `Insomnia --resume-frozen`, and keeping the entry when the bundle is removed or its Info.plist lacks `InsomniaResumeFrozenVersion`
- Existing Low Power Mode preference and saved audio restoration
- Low Power Mode on macOS 27, where `pmset -g custom` prints `powermode` and no `lowpowermode` (a session on battery with the lid closed and "Turn on Low Power Mode" on, or below the Low Power floor): the log has no "could not read low power mode" line, `pmset -g custom` shows `powermode 1` under Battery Power while the mode is on, and the session end leaves it at `0`; with High Power set beforehand (`powermode 2` under Battery Power), the read is refused, the log says so, and `powermode 2` is still set after the session
- App Nap opt-in: previous `NSAppSleepDisabled` put back at session end, by the backstop after a force-quit, and by uninstall
- App Nap on macOS 27, where `defaults read` of a missing key prints "Could not find key 'NSAppSleepDisabled' in domain '<id>'." or "Domain '<id>' not found.": an `appNapOverrides` entry whose key is already gone (deleted by hand after a force-quit) is cleared by the agent with "the key is already absent" and the run exits 0, and uninstall counts agent apps without the key as checked, not unreadable; with a sandboxed agent app on the list (one with `~/Library/Containers/<id>`), its container's preferences have no `NSAppSleepDisabled` left after the agent clears its entry
- Battery/thermal event behavior on supported hardware
- A timer or floor-rule end with the lid closed puts the Mac to sleep (trigger it with a short timer and with the battery end floor, never by heating the Mac; with an external display in clamshell mode it stays awake; closed at a desk with the display then unplugged, it sleeps about 2 s after the end; a display unplugged and plugged back in within 1 s as the timer ends keeps it awake)
- The same end with its `disablesleep 0` left running, as in the next item: open the lid for more than 2 s and close it again before the command exits. The log shows "lid opened, so the sleep owed for the closed lid is no longer requested", and no "sleep requested" line follows once the command exits
- A `sudo pmset` that ignores SIGTERM: left running, lock held, journal intact, quit refused until it exits
- The same command with the app force-quit: the backstop does not take the lock until the command exits; the relaunch names the pid from `unfinished-command.json`, and at its next retry after the command exits (retries start 30 s after each refusal) resumes the session with its battery floors
- A left-running `disablesleep 0` that exits 0: the end finishes without running it again
- After that command exits: Low Power Mode ownership matches the mode, and a lid open made meanwhile is undone
- `SleepDisabled 1` set by hand with no session: left alone and reported at launch, not cleared
- A journal clear the backstop finishes: `chflags uchg` state.json, choose End (the menu shows "sleep restored but the journal entry could not be cleared"), `chflags nouchg`, wait for the next backstop run to log "journal cleared"; the next menu opening has no error line
- Unreadable battery (IOKit miss) ends the session on a laptop after the second read; desktop unaffected
- Settings battery menus keep the end floor below the Low Power Mode floor by moving the other menu
- "Show the countdown in the menu bar" off: a start leaves only the eye, open, with no countdown or end control and the item no wider than idle; the right-click menu leads with the time left and End session ends the session and closes the eye; clicking the eye still opens the extend pills; turning the setting on or off mid-session changes the bar at once
- During a session on battery, a Low Power Mode floor raised above the charge in Settings switches the mode on within seconds and lowering it switches it off, and the thermal rules toggle applies at once
- Heat hold when serious heat happens during a supervised session on a ventilated desk (never heat the Mac to test it): Low Power Mode comes on once, stays on at fair and goes off at nominal with "Thermal state is back to nominal."; the right-click menu, and the popover in Popover style, show "Thermal: serious" and "Low Power Mode set by Insomnia" meanwhile; with "Keep Low Power Mode on until the Mac fully cools" off it goes off at fair instead, and turning the setting off while the mode is held at fair releases it at once
- First launch over an existing install tightens Application Support/Insomnia and Logs/Insomnia to 0700 and their files to 0600
- Keep the screen on and unlocked (Settings > General, off by default), with Lock Screen set to require a password immediately: with it on, `pmset -g assertions` lists Insomnia's `PreventUserIdleDisplaySleep` named "Insomnia session: keep the screen on and unlocked" for the whole session, with "Timeout will fire in" the time left (an extend moves it), and the screen is still unlocked after the Mac sits idle past its `displaysleep` minutes (`ioreg -n Root -d1 | grep CGSSessionScreenIsLocked` prints nothing); a lid close with "Turn off the display and keyboard backlight" on logs "display sleep not requested: keep the screen awake is on", leaves the panel at brightness 0 and the screen unlocked, and the open restores the brightness; with "Lock the screen" also on, the close still locks the screen and the open asks for the password; the assertion is gone after a normal end, after turning the toggle off mid-session and after a force-quit, and the display then sleeps and locks after its idle time; with the toggle off, a session holds no display assertion

### Menu bar

- A session with the lid open holds the app near idle: start a session, wait
  10 s, then sample `ps -o %cpu= -p <pid>` every 0.5 s for 20 s. The mean
  stays under about 5%, and the countdown still changes every second. It read
  about 46% before the countdown stopped animating its digits
- With Countdown set to End time in Settings, a running session shows its end
  time in the bar, the right-click menu has a Time left line, and switching
  the setting while the session runs changes the bar at once. Start a
  session, wait 10 s, then sample `ps -o %cpu= -p <pid>` every 0.5 s for 20 s:
  the mean stays near zero (under about 0.1%)
- With a session running and the lid open, put the displays to sleep
  (`pmset displaysleepnow`) and touch nothing for a minute: insomnia.log
  says `displays asleep: countdown redraw stopped`, and the app's CPU time
  (`ps -o time= -p <pid>`) barely moves over that minute. Force-quit the app
  and open it again while they sleep: the resumed session's CPU time barely
  moves either. On wake it says `display awake: countdown redraw restarted`
  and the countdown shows the time left at once

### Lid close

- Lid-close/open and safe recovery of explicitly selected test processes
- Lock the screen on: a real lid close during a session locks the login session (the open asks for the password), the Mac stays awake (no Sleep in `pmset -g log` between close and open) and insomnia.log says "screen locked on lid close"; with the setting off nothing locks
- Freeze-all scope with agents running (Cursor/T3 Code/Claude untouched)
- Real lid close with freeze-all on while an agent drives a Cua Spaces sandbox: none of Cua Spaces' processes stopped (`ps -o stat` shows no `T`), the sandbox work continues, other Dock apps frozen; again with `com.trycua.spaces.macos` on the explicit freeze list: it is stopped and resumed at the lid open
- Freeze-all off on a fresh config.json (list only) and on with a terminal, a non-Chrome browser and a JetBrains IDE open (all untouched)
- Real lid close with freeze-all on during a Zoom or Teams call on AirPods, with Wispr Flow or Granola taking notes: none of their processes stopped (`ps -o stat` shows no `T`), the call and the notes continue, other Dock apps frozen, sound muted
- Upgrade notice: install over a build whose config.json has `freezeAllApps: true` and `muteOnLidClose: false`; the first launch posts one "Lid-close settings changed" notification and shows the same line in Settings (also with notifications off for Insomnia), both settings change and config.json gets `lidCloseDefaultsApplied: true`; a setting turned back stays back after a relaunch with no second notice; Dismiss removes the line; a fresh install shows no notice
- Mute with a changing output: close the lid on AirPods, put them in the case so the speakers take over, open the lid; the speakers keep their volume and mute and the AirPods are unmuted when reconnected. Close the lid again on the speakers while the AirPods are still away: the speakers are muted too, and the next lid open restores them
- Mute on an output without volume control: pick a monitor's speakers over HDMI or DisplayPort (the volume slider in Sound settings is greyed out) and close the lid; the log has `muted <uid> (was volume none, ...)` and no `mute on lid close failed`, the monitor goes silent, and the next lid open unmutes it
- Output away at session end: close the lid on AirPods, put them in the case, choose End; sleep is restored, the notification and the menu say the AirPods are still muted. Take them out with Insomnia running: their volume comes back and the menu line goes. Again with Quit instead of End, then launch Insomnia with the AirPods connected: restored at launch. "Stop waiting for AirPods" drops the entry and leaves them muted; uninstall stops while one is waiting
- Backstop and uninstall over saved audio of an output device renamed to `Headset \u0041` (a Bluetooth headset renamed in Bluetooth settings, the lid closed on it with muting on, then the app quit with `kill -9` and the session left to expire): the backstop log has no "malformed" and shows "pmset -a disablesleep 0 ok", state.json keeps the headset's entry, and the next launch with the headset connected restores its volume and mute
- Lid close with a freeze-list app stopped beforehand by `kill -STOP` (left stopped on lid open, not in the journal)
- Lid close during a session after `chflags uchg` on state.json (mode 0444 is not enough: the app writes a new file and renames it over state.json, and rename needs write access only to the folder): no process stopped, every app logged as left running; `chflags nouchg` before lid open
- Closed-display mode: with an external display, start a session with the lid closed (the countdown changes every second, no "low power mode on (lid closed)"), then open and close the lid (no lid actions, the countdown keeps running); let the display sleep and wake (no lid actions); unplug the display with the lid closed (the lid actions run without the display and keyboard darkening, "lid closed" in insomnia.log, the Mac stays awake), plug it in again (every lid action undone, the countdown runs); then close the lid with no display attached and plug one in (nothing undone, the lid still counts as closed), open the lid (every lid action undone)
- Simulated lid close/open via scripts/simulate-lid.sh on a build installed with `INSOMNIA_LID_SIMULATION=1 ./scripts/install.sh` (the launch log, status menu and Settings show "Lid simulation build")
- A normal install (no `INSOMNIA_LID_SIMULATION`) ignores scripts/simulate-lid.sh during a session: no log line, no lid actions, trigger file left in place; no "Lid simulation build" marker anywhere
- Docker Desktop idle/busy behavior with another Docker context selected
- Docker rule off on a fresh config.json (no `docker ps`, Docker untouched) and on with a container started between the two idle checks (Docker untouched, both checks logged with their answers)
- Docker rule on, lid opened while an idle check is still running (Docker never paused, the display and frozen apps restored without waiting for `docker ps`, insomnia.log says the lid opened during that check), and a session started with the lid already closed (no countdown redraw until the lid opens)
- tmux cancellation with a dedicated disposable pane
- tmux nudge on the user's own tmux server: marked pane gets `continue` only, Enter toggle submits it, unmarked pane untouched
- Headed-browser throttling with the lid closed
- Relaunch unthrottled: confirmation alert, profile arguments carried over, a browser that has not quit after 10 s is left as it is and the notification names it, a browser not running 5 s after `open` is reported
- Relaunch failure while Insomnia is frontmost: with notifications allowed, the "Browser not relaunched" banner shows without switching apps after the confirmation; with notifications off for Insomnia, the reason is a warning line in the right-click menu
- Comet (`ai.perplexity.comet`): with freeze-all on and Comet running but not on the freeze list, a lid close leaves it untouched; "Relaunch Comet unthrottled" carries its profile arguments over, and the headed-browser throttling check above passes in Comet after it

### Display and keyboard backlight

- Keyboard already off on close, both manually and through ambient auto-adjustment: no new keyboard save or write, no positive cached level restored over manual off, and macOS still adjusts automatically afterward. A positive restore owed from a previous close must survive. A legacy saved keyboard zero clears without a keyboard write, including after a refused restore or a failed journal clear. Repeat close before the two-second reassertion: no delayed write relights the keyboard. An already-off keyboard is left to macOS and may relight while closed; positive ambient-dimmed levels remain a limitation.
- Lid-close display/keyboard darkening and restore
- Darkening still runs under the private-call guards on macOS 26 (close the lid during a session: the log shows "display darkened" and "keyboard backlight off" and no "refused" line; Settings shows no note under the darken toggle)
- Darkening refused on an unmeasured macOS version (a macOS major other than 26 or 27, or a `KeyboardBrightnessClient` whose methods changed: the log shows the "refused" line once and "skipped" at lid close, nothing is journaled for that device, and Settings names the reason under the darken toggle; with both refused the log shows "display sleep not requested" and the panel is lit when the lid opens; a level saved by the earlier build stays in state.json with `displayRestoreRefused` or `keyboardRestoreRefused` after the first open or launch, the menu says it could not be restored on this macOS build and names each saved level, Settings shows the saved level under the darken toggle, no "Restore incomplete" follows, and the backstop log does not fail for it)
- A kept brightness on a build that can make the call (after a refused restore, set the keyboard backlight by hand, put the display to sleep, then launch that build and wake the display): the log shows "not read: macOS has the backlight suppressed or dimmed" and then "set since its restore", and the backlight stays at the level set
- A kept keyboard backlight when a session ends with the lid closed, on a build that can make the call: the log shows "the lid is not known to be open, so the kept value is not read", and about a minute or less after the lid opens, with no session, "set since its restore" or "keyboard backlight restored"
- A kept brightness at a launch with no session and the lid closed (an external display in clamshell mode, after a refused restore), on a build that can make the call: the log shows "not read: the lid is not known to be open" for each kept device and nothing is written, and once the lid opens "set since its restore" or "restored"
- A kept display brightness restored late during a session (launch with the display asleep after a refused restore, wake it, start a session at once, wait for "display restored", then close and open the lid within 30 s): the close logs "display darkened (was brightness" with the restored level, and the open brings the panel back at that level, not black
- A kept display brightness under Insomnia's own Low Power Mode, on a build that can make the call (after a refused restore, set the display by hand, start a session on battery below the floor so Insomnia switches the mode on, then open the lid): the log shows "under our low power mode, which rescales it" and nothing is written; once the mode is off, "after our low power mode was or may have been on in this run" and nothing is written, and a close logs "stays journaled and undecided, and the display is not darkened" and the panel goes dark only if the display sleep request is honored; after a relaunch with the lid open, "since the Mac last started" and nothing is written; after a restart, "set since its restore" with the level set by hand, and a close and open after that bring back that level
- A kept display brightness over a restart with Insomnia's Low Power Mode claimed (as in the row above, quit the app with `kill -9` while the mode is on, restart the Mac, set the display by hand, then launch on battery): the log shows "journaled as ours before the Mac last started, reads on" or "reads off; it may have gone off only a moment ago"; either way nothing is written and the display is not darkened at a close until the next restart, and after it "set since its restore" with the level set by hand. After an open under the mode read the panel above 0, set the display to 0 by hand, relaunch and then restart: the kept value never comes back over that 0, after the restart the log shows "only a reading above 0 tells them apart" and the entry stays in state.json, and once the display is raised above 0 by hand, "set since its restore" with that level
- A kept display brightness when the recovery agent switches Insomnia's Low Power Mode off after a restart (as in the row above, quit with `kill -9` while the mode is on, restart the Mac, and wait for "pmset -b lowpowermode 0 ok" in the backstop log before launching on battery): the backstop log shows "kept display entry's record given this boot" before "pmset -b lowpowermode 0 ok", state.json's `keptDisplayUnderLowPowerBoot` is this boot's `kern.bootsessionuuid`, the launch logs "since the Mac last started" and writes nothing, and after the next restart "set since its restore"
- Quit while a reading above 0 of the kept display entry is not yet in state.json (as in the restart row above, `chflags uchg` state.json before the launch after the restart that reads the panel above 0, then Quit): the menu says "do not quit until state.json can be written" and Insomnia keeps running; after `chflags nouchg`, Quit within the next retry quits, and state.json has `keptDisplayReadLit`
- The recovery agent when state.json refuses writes over a kept display entry (as in the agent row above, `chflags uchg` state.json in the new boot before the agent runs): the backstop log shows "Low Power Mode left on, keeping journal entry for retry", `pmset -g` still shows lowpowermode 1, and sleep is restored; after `chflags nouchg`, the next run logs "record given this boot" and then "pmset -b lowpowermode 0 ok"
- Quit while the clear of a settled kept display brightness is not yet in state.json (after a refused restore, set the display by hand above 0, `chflags uchg` state.json, launch with no session so the log shows "set since its restore", set the display to 0 by hand, then Quit): the notification says "do not quit until state.json can be written", Insomnia keeps running and Start is refused; after `chflags nouchg`, the next retry clears the entry from state.json, Quit quits, and a relaunch leaves the display at 0
- A kept display brightness read above 0 that a close under the closing lid reads at 0 (as in the row above, after the launch that leaves the entry waiting, keep the display asleep until the session starts, wake it with auto-brightness on, then close the lid in a dark room before the next re-read): the close logs "where auto-brightness under the closing lid may have pulled it down" and "stays journaled and undecided", nothing is written at the close or the open, and while the panel reads 0 the open and every re-read log "only a reading above 0 tells them apart" and the entry stays in state.json; once the panel reads above 0, "set since its restore" with that level, and the kept value is never written
- The same entry across a relaunch (as in the row above, quit Insomnia after the close with the lid still closed, open the lid, and relaunch Insomnia while the panel still reads 0): the launch logs "only a reading above 0 tells them apart" while the panel reads 0, nothing is written, and once the panel reads above 0, "set since its restore" with that level
- Backstop and uninstall with a hand-edited state.json whose `keptDisplayReadLit` is `1e-400` (a copy of a journal from the restart row above, in a test home): the backstop logs "is unreadable or malformed; nothing undone, evidence kept", uninstall prints "state.json is unreadable or malformed" and removes nothing, and state.json is unchanged

### Menu bar

- On macOS 27, with a light and a dark menu bar: the eye, countdown, end ring and pills read on both; holding the ring ends the session after about 0.6 s with the button still down; a short tap or sliding off the ring does nothing; the countdown and the eye still open the pills
- On macOS 26: a click on the countdown opens the pills even if the pointer moves on right after it; sliding off the ring just before it closes does not end the session

### Hotspot

- Hotspot permission, association, cancellation, and reconnect
- An iPhone hotspot named `Name’s iPhone` (U+2019), with the SSID typed in Settings with a straight apostrophe: the outage join finds it on the first attempt and insomnia.log has "found as" with the typographic name
- Hotspot password after a reinstall: menu and Settings report it unreadable, no prompt during an outage, re-save replaces the item (prompt on Save allowed)
- Settings location note matches what System Settings shows after the grant

### Settings

- Settings… from the menu bar icon opens the window in front of the active app, in light and dark appearance, with minimize and zoom dimmed. The page is about 1,790 pt tall, more than most screens show, a 1440p external display included. The window opens no taller than the screen, and the form scrolls to Open at login
- Edit Apps: an app added from the running-apps menu or with Choose…, including one never opened (just unzipped), shows once with its name and icon, set to Keep running; switching it to Freeze when lid closes moves it from `agentList` to `freezeList` in config.json and the next lid close freezes it; Apple apps and Docker Desktop cannot be set to freeze. An app config.json names on both `agentList` and `freezeList` shows once, as Keep running, in Edit Apps and in the summary lines on the page; choosing Keep running for it leaves it only on `agentList`. An Apple app or Docker Desktop that config.json names on `freezeList` alone shows as Keep running, and its Remove button takes it off
- Edit Apps after removing Terminal: Choose… with /System/Applications/Utilities/Terminal.app adds it back as Keep running with its Freeze choice dimmed, `agentList` in config.json ends with `com.apple.Terminal`, and with App Nap turned off for apps that keep running, the next session sets NSAppSleepDisabled for it
- Battery: the caption under End the session below matches what the pickers do; with the end at 10%, choosing Never for Low Power Mode turns the end to Never, and choosing 10% for Low Power Mode moves the end to 5%
- Hotspot name: the field suggests networks this Mac has joined; typing a straight apostrophe offers an iPhone's curly name, choosing it saves that exact name, and the next outage joins it
- Hotspot sheet while a save waits on a keychain dialog: Done is dimmed and Escape leaves the sheet open until the dialog is answered; a denied save shows its notice in the sheet, and Done works again
- Hotspot sheet with many tmux panes: with 30 tmux targets in config.json and the tmux section open, the sheet ends inside the Settings window, Done stays on screen, and the form scrolls to the last target and the Add row

### Install, upgrade and uninstall

- Install/upgrade/uninstall with recoverable failure conditions
- Settings > General shows the version from the installed bundle's Info.plist, and the launch line in insomnia.log carries the same; "Check for updates" names the newest stable and nightly tags as the releases page shows them and says whether the installed version is behind, and with Wi-Fi off it shows "Could not check" with the reason, the log has the failure line, and nothing else changes
- Recovery agent refuses to run after the installed bundle or its sealed backstop.sh is modified, and logs why. For the native command, confirm the strict in-process verification refuses the edited resource before `/bin/bash` starts; restore the matching signed bundle before continuing.
- Running app refuses to arm (session start refused, reason shown) after its installed bundle is edited or re-signed under it
- Upgrade whose new agent fails to load puts the previous bundle back and reloads the previous agent, on a working Mac
- Upgrade whose new agent plist cannot be saved, and a rerun after an install killed mid-swap, leave the app and the agent's plist matching, on a working Mac
- Upgrade whose bundle rename is refused (the new build cannot be moved in, or the previous app cannot be moved back) puts the previous app back and reloads its agent, or keeps both bundles and prints the commands, on a working Mac
- Install whose `sudo -n -l` check or `launchctl` call stalls while it holds the recovery lock (for example a directory-service lookup that does not answer) stops after 30 s and releases the lock, and the agent's next run can take it, on a working Mac
- Install from a release zip with `install.sh --allow-unverified-origin --app` on a working Mac, first launch of the downloaded app
- Installed bundle from a release zip has no group or other write bit and no ACL (`ls -leR ~/Applications/Insomnia.app`), keeps its quarantine flag (`xattr -p com.apple.quarantine`) and passes `codesign --verify --strict --deep`, on a working Mac
- `uninstall.sh` run from a release zip unpacked in `/tmp` runs the installed app's sealed `backstop.sh` after `codesign --verify`, on a working Mac
- `install.sh` and `uninstall.sh` from a release zip unpacked in `/tmp`, with a `build-app.sh` and a `backstop.sh` added to the unpacked folder, run neither (install without `--app` stops, uninstall runs the sealed copy), on a working Mac
- `install.sh --app` from a release zip stops with the Apple Silicon message on an Intel Mac, and installs on an Apple Silicon Mac from a Terminal running under Rosetta
- Install or uninstall whose own process is killed (`kill -9 <pid>`) during a `launchctl bootout` keeps the recovery lock until that bootout has ended or been stopped, about 33 s at most, and the app started afterwards keeps its agent loaded, on a working Mac
- The installed recovery agent on the supported macOS release: launchd bootstraps its plist, loads it at login and runs its verify-then-exec command line, and the agent recovers a session after the app crashes
- The installed agent's plist is the one install.sh wrote
- A source install end to end: `./scripts/install.sh` builds, signs and installs the app with the administrator password, and stops while a running app refuses to quit
- Install and uninstall with Kong's Insomnia API client open: `codesign --verify -R='anchor apple generic and identifier "com.insomnia.app" and certificate leaf[subject.OU] = "FX44YY62GV"' <pid>` exits 0 for the client and 3 for this app; each script prints "Ignoring pid <pid>: it is Kong's Insomnia API client (com.insomnia.app, team FX44YY62GV), not this app." once, leaves the client running and goes on; with this app running too, each still asks it to quit and stops while it refuses, on a working Mac

### Release channels

- Release workflow end to end: tag push, tests, package, attestation, GitHub Release, `gh attestation verify` of the download
- Nightly channel end to end: scheduled run on `main`, tag `nightly-<date>-<commit>` created by the workflow, prerelease not marked Latest, `gh attestation verify --source-ref refs/heads/main --source-digest <commit>` of the download, and a second run on the same commit skipped before building

### Launch at login

- Launch at login survives a reinstall by install.sh, including a second install.sh run on the same unchanged build (switch on, reinstall, relaunch: the log shows the launch-time check, System Settings > General > Login Items lists Insomnia as enabled, and the Settings switch reads on; a pending approval shows the note and the Open Login Items button)
- Launch at login heals on the first upgrade from a build without the install record (switch on in the previous build, upgrade with install.sh, relaunch: the log shows "registering once and recording the install", Login Items lists Insomnia, and config.json has `launchAtLoginInstall`)
- Launch at login removed in System Settings stays removed (switch on, relaunch once so the install is on file, remove Insomnia under System Settings > General > Login Items, relaunch: the log says the removal was respected, the Settings switch is off, and Login Items does not list Insomnia again)
- Pending approval withdrawn from Settings (switch on while macOS reports it waiting for approval, turn the switch off: Login Items no longer lists Insomnia and the next launch does not register it)
- Approval given in System Settings shows in an open Settings window (turn the switch on, approve under Login Items, click back into the Settings window: the pending note goes away without reopening the window)
