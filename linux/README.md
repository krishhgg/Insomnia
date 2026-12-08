<h1 align="center">Insomnia for Linux</h1>

<p align="center">
  <strong>Keep your Linux laptop awake for a set time, lid closed too.<br>
  When Wi-Fi goes bad, fall back to your phone hotspot, and come back after.</strong>
</p>

<p align="center">
  The Linux version of Insomnia: the same idea and the same eye, built on systemd
  and NetworkManager. It is separate from the macOS app and shares no code with it.
</p>

---

> **Use a hard, ventilated surface, never a closed bag.** A laptop that stays
> awake with the lid shut still makes heat. insomnia ends the session if a
> sensor passes `max_temp` (90 °C by default), but that is a backstop, not a
> safety guarantee.

## What it does

- **Stays awake for as long as you say.** `insomnia 2h`, `insomnia 90m`. When the
  time is up, normal sleep comes back by itself.
- **Lid closed is fine.** It holds a systemd lock on sleep, idle *and* the lid
  switch. No system files are changed, and the lock disappears the moment
  insomnia exits, even if it crashes.
- **Hotspot fallback.** Every 20 s it checks your Wi-Fi. After 3 bad checks in a
  row (weak signal or no internet) it joins your phone hotspot. If the hotspot
  loses internet and your old Wi-Fi is back, it returns there.
- **Gives your data back.** When the session ends it switches back to the Wi-Fi
  you were on, so the phone's data is not used afterwards.
- **Knows when to stop.** It ends early if the battery drops below 15 % or a
  sensor gets too hot, so the laptop can sleep.
- **Eye in the top bar.** Open eye means awake, crossed eye means off. Pick
  1, 2, 4, 8 or 12 hours, or turn it off.

## Install

Needs a systemd + NetworkManager desktop (Ubuntu, Fedora, Debian, Mint, Pop!_OS…)
and Python 3.10 or later. Everything is installed for your user only.

```bash
git clone https://github.com/krishhgg/Insomnia.git
cd Insomnia/linux
./install.sh --autostart      # leave out --autostart if you do not want the eye at login
```

For the eye icon on Ubuntu/GNOME:

```bash
sudo apt install gir1.2-ayatanaappindicator3-0.1
insomnia-tray &
```

To remove it: `./uninstall.sh` (add `--purge` to also delete your settings).

## Using it

```bash
insomnia --check     # what it sees right now: Wi-Fi, internet, battery, heat. Changes nothing.
insomnia             # awake for 4 h
insomnia 1h30m       # awake for 1 h 30 m; Ctrl+C ends early
```

## Hotspot fallback

1. Turn on the hotspot on your phone and connect to it once from the laptop, so
   NetworkManager saves it.
2. Find the saved name: `nmcli -t -f NAME,TYPE connection show`
3. Put it in `~/.config/insomnia/config.ini`:

```ini
[insomnia]
hotspot = My Phone
```

Leave `hotspot` empty and insomnia only keeps the laptop awake. All settings,
with their defaults:

| Setting | Default | Meaning |
|---|---|---|
| `hotspot` | empty | Saved connection name of the phone hotspot |
| `weak_signal` | `30` | Wi-Fi signal % below which a check counts as bad |
| `strikes` | `3` | Bad checks in a row before switching |
| `interval` | `20` | Seconds between checks |
| `min_battery` | `15` | On battery, end the session below this % |
| `max_temp` | `90` | End the session at this many °C |

## How it works

`insomnia` re-runs itself under
`systemd-inhibit --what=sleep:idle:handle-lid-switch --mode=block`. That lock is
the whole trick: while the process lives, logind will not suspend on idle or on
the lid, and when it exits the lock is gone. Wi-Fi checks use `nmcli`; battery
and temperature come from `/sys`. The script is one file of standard-library
Python with no dependencies.

You can see the lock while a session runs:

```bash
systemd-inhibit --list | grep insomnia
```

## Limits

- If your system is already set to ignore the lid (`HandleLidSwitch=ignore`
  in `/etc/systemd/logind.conf`), the lid lock changes nothing, because the lid
  never suspends anyway.
- Some desktops ask for a password before an app may block the lid switch. If
  `insomnia` exits at once with an "access denied" error, that is why.
- The eye icon needs an AppIndicator-capable top bar (Ubuntu's default does).
- The hotspot fallback needs NetworkManager. It switches Wi-Fi only; it never
  touches wired or VPN connections.

## Development

```bash
cd linux && python3 -m unittest discover -s tests -v
```

The tests drive the switching rules and a full session with fake network
readings. They never change your real network or power settings.

## Credits and license

Linux port by Soham Agarwal, under the repository's MIT license, see
[LICENSE](../LICENSE).
