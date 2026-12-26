# Auto

Auto starts a session while something works and ends it 60 seconds after the
last work stops. It is off by default. Turn it on with **Auto** next to the
duration fields or under Automatic in Settings.

| Work | How it is noticed | Counts while |
|---|---|---|
| Claude Code | `~/.claude/sessions/<pid>.json` | the status is `busy` and the process runs |
| Codex | `~/.codex/sessions/**/rollout-*.jsonl` | a turn has started and not ended, for at most an hour of silence |
| OpenCode | a small plugin, only after you turn on Follow OpenCode | a session is busy |
| Downloads | unfinished browser files in `~/Downloads` | the file grew in the last 2 minutes |
| Terminal commands | the process list, every 10 seconds | the command used CPU or the disk in the last 3 minutes |
| Apps you chose | macOS says when one opens or quits | the app is open |

Claude Code and Codex do not document these files, so an update of theirs can
stop the detection. Insomnia then sees no work and the Mac sleeps as usual.

- **The lease is short.** A session lasts 30 minutes and is renewed while work
  goes on. If Insomnia dies, the recovery agent ends it at that time.
- **Your word comes first.** After you end an automatic session, Auto stays
  out until that work has stopped. A session you start yourself keeps its own
  end, and Auto takes over only if work is still going as it runs out.
- **Battery and heat rules** end an automatic session like any other, and none
  starts below the battery level that ends one.
- **The screen** can stay on while plugged in, or on battery during work. Both
  are separate switches, off by default, and only apply with the lid open.
- **Terminal commands** are shown by name and subcommand only, such as
  `npm install`, because other arguments can hold passwords. Editors, shells,
  `ssh` and similar programs that wait for you do not count.
- **Going to a terminal tab** uses AppleScript for Terminal and iTerm2, so
  macOS asks once. Other terminals only come to the front.
- **Today's log** is a file per day in Insomnia's Application Support folder,
  kept for 30 days. Nothing leaves the Mac.
