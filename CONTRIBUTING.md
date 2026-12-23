# Contributing

Build Insomnia on macOS 26 or later with Xcode and Swift 6.2 or later.
Pull requests should include regression tests for changed behavior and pass
the build, test, and shell-script checks.

## Test on your Mac

From the repository root, run these tests without installing Insomnia.
They check that app files stay in a temporary home and that session commands
save a session, extend its deadline and clear the saved session when it ends.

```sh
swift test -j 2 --filter 'TestIsolationTests|SessionCommandTests/testCommandsRunLikeTheirMenuActions'
```

For a broader run on your Mac, skip these three suites. Leave them to
hosted CI or an isolated macOS VM. Run it from a normal terminal, because
tests that use `sandbox-exec` can fail inside another sandbox.

```sh
swift test -j 2 --skip 'UIStatusTests|UIStartupTests|KeychainStoreTests'
```

This run still opens windows and menu bar items, and they can take keyboard
focus. Don't type in other apps until it finishes. `SettingsTests` also
registers a throwaway app with Launch Services, then unregisters and
deletes it.

Read the XCTest results. For the quick check, look for `TestIsolationTests`
and `testCommandsRunLikeTheirMenuActions` to pass. A filter can exit
successfully with `No matching test cases were run`. If the count is zero
or a case is missing, use `swift test list -j 2` to check its name.

Check the skip count and reasons too. The suites excluded by `--skip` never
start. Cases marked `skipped` don't count as passes. The tmux integration tests
use private servers and skip unless tmux is at one of the
[paths the app checks](Sources/Insomnia/System/TmuxNudge.swift). CI installs it.

To focus on one suite, keep `--skip` and add a filter to the broader command.
For example, `--filter '\.StoreTests/'` selects just `StoreTests`. A bare
`StoreTests` pattern also matches `KeychainStoreTests`.

| What changed | Local tests |
|---|---|
| Session commands or overlapping start and end requests | `SessionCommandTests`, `RecoverySafetyTests` |
| Saved sessions, journal recovery or failed power restoration | `StoreTests`, `ReconcileTests`, `SleepGuardReadBackTests` |
| Lid close and reopen, including which processes resume | `LidActionsTests`, `ReconcileLidGatingTests`, `FreezerTests` |
| Recovery agent, installer or uninstaller | `LaunchdBackstopTests`, `RecoveryScriptTests` |
| Hotspot failover | `NetworkFailoverDriverTests`, `NetworkFailoverCancellationTests` |
| Sending keys to tmux panes | `TmuxLiveRunnerTests`, `TmuxTargetResolutionTests` |

Tests with injected services and VM runs can't prove that a Mac sleeps or
restores its settings after a lid close. Run the affected
[hardware checks](docs/releasing.md#real-mac-checks-before-a-release) only
under supervision with separate approval. See [Real-Mac evidence](#real-mac-evidence)
for which changes need a report on the exact commit.

## Continuous integration

GitHub-hosted CI runs the full suite on macOS for every pull request and push
to main. [The required checks](#how-a-pull-request-merges) name each version.
If you open a pull request from a fork as an external contributor, the owner
must approve the run first. The [Mac mini VM workflow](docs/mac-mini-ci.md)
is optional and isn't a required check.

A hosted macOS job parses `scripts/*.sh` and `.github/scripts/*.sh` with
`/bin/bash -n` under the system bash 3.2 and greps them for bash 4 builtins
and expansions (`mapfile`, `declare -A`, `${x,,}`), because the LaunchAgent,
install.sh and uninstall.sh run under 3.2 and ShellCheck on Linux does not
catch those. Before `swift test`, the job builds the release with
`-Xswiftc -warnings-as-errors`, so a compiler warning fails the build.
Linux jobs run ShellCheck over `scripts/` and
`.github/scripts/` and actionlint plus zizmor over `.github/workflows`. The
Codex bot (the ChatGPT Codex connector) reviews a pull request when it opens
or is marked ready for review. A push does not start a new review, so after
your last push, comment `@codex review` to have it review the new head.

The ShellCheck job, with the ShellCheck version it pins, also lists every
finding that a directive hides in `scripts/`, and fails unless the list
matches `.github/shellcheck-hidden.txt`. A directive covers the next
command, so a `{` added after an existing one and a `}` at the end would
put the rest of the script under it without touching the directive. If
your change hides something new on purpose, copy the list CI prints into
that file. The file counts as config, so the owner OKs the change. The
check also fails if a `# shellcheck` stands outside a comment, in a
string, a here-document or backticks, since it could not then remove the
directives without changing how the script parses.

## Writing tests

Use injected system dependencies and temporary journals for automated tests.
The test bundle links the InsomniaTestHome target (Tests/InsomniaTestHome),
whose constructor points `INSOMNIA_HOME` at a throwaway directory when the
bundle loads, before XCTest runs anything and whatever `--filter` is used,
so no test writes to the real ~/Library/Logs or ~/Library/Application
Support. TestIsolationTests fails if INSOMNIA_HOME is unset or missing, or
if any path the app resolves, such as the log a default-argument line goes
to, falls outside it or inside the real ~/Library.
Do not execute installation, uninstallation, power-setting changes, process
freezing, or hotspot switching against a contributor's working machine as part
of the test suite. Never embed credentials or personal SSIDs in fixtures or logs.

For lifecycle changes, test suspension at asynchronous boundaries, shutdown
during in-flight work, failed restoration, persistence failures, and recovery
after interruption. Assert observable settings and journal consistency, not
only that a mock method was called.

Codex bot reviews and passing CI provide review evidence, not a safety
certification. Real-machine validation requires a supervised, separately
approved run on a ventilated surface with recoverable work. Record the exact
revision, macOS/hardware versions, observed result, and remaining limitations
in the release validation record. New behavior that needs a real-Mac check
adds an item to the "Real-Mac checks before a release" list in
docs/releasing.md. Never stress or heat a machine in a bag. A pull request
also needs its own real-Mac report before it merges; see "Real-Mac evidence"
below.

The app icon is the menu bar's open eye on a charcoal tile.
[AppIconArtwork](Sources/Insomnia/UI/AppIconArtwork.swift) draws it from the
same [vector geometry](Sources/Insomnia/UI/EyeMarkGeometry.swift) as the menu
bar's closed eye, which opens while a session runs. After changing the
artwork, run `./scripts/generate-app-icon.sh`. It regenerates the packaged PNG
and ICNS assets and the README's SVG offline, with Xcode's swiftc and
iconutil.

## How a pull request merges

A pull request merges into main only when every check below passes at its
head commit, the newest commit on its branch. GitHub enforces this, for the
owner too. A check belongs to one commit, so any push to the branch,
including a maintainer's fix or a merge of main, starts every check over.

| Check | Passes when |
|---|---|
| Swift test and release build (macOS 26) and (macOS 27) | `swift test` and the release build pass on both hosted macOS versions |
| ShellCheck scripts, Lint workflows | ShellCheck, actionlint and zizmor find nothing |
| merge-gate/codex-bot | the Codex bot reviewed the head and found nothing |
| merge-gate/accepted | the owner added the `accepted` label |
| merge-gate/evidence | the maintainer checked a real-Mac report for the head, or the pull request only changes paths listed under "Real-Mac evidence" |
| merge-gate/config | the pull request leaves the config that steers checks alone (listed below), the owner wrote it, or the owner OK'd those changes at the head |
| merge-gate/codex | the maintainer's Codex review of the head has nothing open |

Every review conversation must be resolved too, and the branch must merge
into main without conflicts. Each CI job must also have tested the pull
request merged with the current main. When main moves, the maintainer
reruns CI, which leaves your head commit and your report as they are. The
[merge gate workflow](.github/workflows/merge-gate.yml) posts the
merge-gate statuses it can decide from GitHub's data and marks the rest
pending with the reason; [merge-gate.sh](.github/scripts/merge-gate.sh)
describes each one.

`accepted` is the owner's decision that Insomnia should have the change at
all. Before you build a new feature or change a default, open an issue so
that is settled first.

`config` exists because some files can switch off a check: a pull request
from a fork runs the workflow files on its own branch, and an AGENTS.md
file on the branch can steer a review agent. So the gate passes a change
without the owner's OK only when every file it touches is one of these
kinds:

- Swift files under `Sources/`, and `.swift`, `.h` or `.c` files under
  `Tests/`
- `.md`, `.html` or `.svg` files under `docs/`, and `.md` files under
  `skills/`
- `.sh` or `.swift` files directly in `scripts/`, except
  `scripts/check-lid-simulation-gate.sh`, which CI runs
- `.plist` files under `Resources/`
- `README.md` and `LICENSE` (`SECURITY.md` and this file set the project's
  policy)

Even there, some files count as config:

- a name starting with a dot, such as `.greptile/` or `.shellcheckrc`
- an `AGENTS.md`, `AGENTS.override.md`, `CLAUDE.md`, `CLAUDE.local.md` or
  `GEMINI.md`, which review agents follow
- a file whose diff adds a ShellCheck directive (`# shellcheck ...`) or a
  Swift `@diagnose` or `@warn` attribute in any spelling, since those switch
  off warnings from inside the file
- a file GitHub shows no diff for, because it is too big or binary, unless
  it was deleted. No reviewer can read it, one NUL byte makes a script
  binary, and a script could source it.
- a symlink or a submodule. CI follows a symlink, so `scripts/x.sh`
  pointing at an image would be linted with whatever the image holds.

Anything else, such as `.github/`, `Package.swift`, an image or a new kind
of file, waits for the owner. The kinds in the first list pass only in the
case shown there, so `scripts/backstop.SH` counts as config: CI's
`scripts/*.sh` checks would skip it, but a Mac still opens it as
`scripts/backstop.sh`. The Mac runners check out to a disk that treats `S`,
`s` and look-alikes such as `ſ` as one letter, so the names that count
match in any case, and any name with a non-ASCII character counts.

CI runs your code, so a test could make a check pass without doing its
work. The release build and the lid check run before the tests for that
reason, and the Codex review looks for tests and sources that skip, weaken
or tamper with checks.

### Pictures for changes you can see

A pull request that adds or changes anything a user sees, such as the menu
bar item, its menu or popover, Settings, an alert, a notification or the
app icon, needs pictures in its description, so the owner can tell what
changes before deciding on `accepted`:

- **Screenshots.** Before (main) and after (your head commit), cropped to
  the part that changed. Show light and dark appearance if they differ.
- **A video or GIF** for anything that moves or takes more than one step:
  an animation, a click or hold, a flow from start to end. Record it with
  Screenshot (Shift-Command-5) and drag the file into the description;
  GitHub uploads it.

Take them on your head commit, and replace them when a later push changes
what they show. Keep personal details out of them: Wi-Fi names, your user
name in paths, other apps' windows and notifications.

### Real-Mac evidence

A pull request that changes anything outside `docs/`, `Tests/`, `.github/`,
`.greptile/`, README.md, CONTRIBUTING.md, SECURITY.md, LICENSE and
.gitignore needs a report from your own Mac for its head commit. Post it as
a comment after your last push. If you push again, post a new one. For the
owner's own pull requests, the owner posts it.

- **Build.** A clean checkout of the head commit, with no other pull
  requests applied, installed with `./scripts/install.sh`. Post
  `git rev-parse HEAD` and `git status --short`, which should print nothing.
- **Mac.** Post `sw_vers`, `sysctl -n hw.model` and
  `sysctl -n machdep.cpu.brand_string`.
- **Checks.** Every item in "Real-Mac checks before a release" in
  [docs/releasing.md](docs/releasing.md) that your change can affect,
  including any item it adds. For each one, post the steps you ran with
  times, pass or fail, and the raw output that shows it:
  - the lines of `~/Library/Logs/Insomnia/insomnia.log` for that run;
  - pmset samples from a sampler you start before the check and leave
    running:
    ```sh
    while :; do date '+%T'; pmset -g | grep SleepDisabled; pmset -g custom | sed -n '/Battery Power/,/AC Power/p' | grep -E 'powermode|lowpowermode'; sleep 5; done | tee -a ~/insomnia-samples.txt
    ```
  - `pmset -g log | grep -E ' (Sleep|Wake|DarkWake) '` for that time
    window, which shows whether the Mac slept;
  - any other reading the item names.
- **Not run.** List anything you could not run, and why.

Put long logs in a gist and link it. Run the checks while you are with the
Mac, on a stable, ventilated surface, never in a bag, and with no unsaved
work open. The maintainer checks that the report covers the head and every
affected item, then marks merge-gate/evidence.
