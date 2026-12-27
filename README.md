# ricing

My personal dotfiles for a [Hyprland](https://hyprland.org/) desktop on Arch Linux. This repo tracks only the rice-relevant configs out of `~/.config` (see [`.gitignore`](.gitignore)) — everything else in the home config directory is left untouched.

**Heads up:** the majority of this configuration — especially the entire Quickshell bar — was built with [Claude Code](https://claude.com/claude-code). I described what I wanted, reviewed the results, and iterated from there rather than hand-writing most of the QML/config myself.

Deeper gotchas and the reasoning behind specific config lines live in [`docs/notes.md`](docs/notes.md) rather than cluttering this file — linked from the relevant section below where it matters.

## Installing

```bash
curl -o /tmp/install.sh https://raw.githubusercontent.com/nomminommi23/ricing/main/install.sh
bash /tmp/install.sh          # clones the repo and drops its files into ~/.config
bash /tmp/install.sh --deps   # same, plus installs dependencies via pacman (Arch only)
```

[`install.sh`](install.sh) backs up anything already at the same path to `~/.config-backup-<timestamp>/` instead of overwriting it, and leaves everything else in `~/.config` alone. Re-running it later just does a `git pull`. `--dry-run` previews without changing anything; `--repo=<url>` installs from a fork.

`--deps` only knows `pacman` — see [Requirements](docs/requirements.md) for `apt`/`dnf` package lists on other distros. Either way, log out and back into Hyprland/SDDM (or reboot) afterward.

## Stack

| Piece | Tool |
|---|---|
| Compositor | [Hyprland](https://hyprland.org/) |
| Login screen | SDDM — custom palette-driven theme ([`sddm/aether-rice/`](sddm/aether-rice/)), see Theming below |
| Bar | Custom [Quickshell](https://quickshell.org/) shell (`quickshell/default/`) — replaces Waybar entirely |
| Launcher | Rofi |
| Terminal | Kitty |
| Cursor | Custom Arch-logo cursor set in the rice palette — see Cursor below |
| Notifications | [mako](mako/) — themed from the palette, same as the rest |
| Theming | [`theme/`](theme/) — homegrown palette-driven theme generator (`render.py`), controlled from the Quickshell desktop widget or the CLI |
| Lock screen | [hyprlock](https://github.com/hyprwm/hyprlock) — same palette/wallpaper pipeline as everything else |
| Qt/GTK theming | qt6ct, nwg-look |
| File manager | Thunar (GTK3; themed via the same pipeline) |
| Mouse control | Standalone Quickshell widget, optional/hardware-specific — see Peripheral widgets below |
| RGB control | Standalone Quickshell widget, optional/hardware-specific — see Peripheral widgets below |

## The bar

Waybar has been fully retired. The whole top bar is one Quickshell shell (`quickshell/default/Bar.qml`), instantiated per monitor, with real QML layouts instead of two independent renderers guessing at each other's positions. It includes:

- Logo + per-monitor workspace pills, a taskbar mode (click the logo), and a window switcher (`Mod+Shift+A`)
- Live CPU / RAM / disk / GPU stats pills with hover tooltips, click to cycle/toggle details
- System tray, volume, network, clock (with a calendar popup), and a notification panel fed from mako's history
- A keybinds cheatsheet (`?` button / `Mod+Shift+H`) and a power menu

All stats come from small shell scripts in `quickshell/default/scripts/`, not baked into the QML. See [implementation notes](docs/notes.md#the-bar) for the Hyprland Lua dispatch syntax this relies on and a kitty-fullscreen workaround.

## Cursor

A custom `ArchLogo` cursor theme — every shape redrawn in the rice style, not just the arrow — drawn procedurally in [`hypr/cursor/shapes.py`](hypr/cursor/shapes.py) and built by [`hypr/cursor/build.py`](hypr/cursor/build.py) into a Hyprcursor + XCursor theme (needs `rsvg-convert` and `hyprcursor-util`). After editing `shapes.py`: `python3 hypr/cursor/build.py && hyprctl setcursor ArchLogo 24`. See [implementation notes](docs/notes.md#cursor) for the Adwaita-fallback and Steam/XWayland mechanics.

## Theming

A small homegrown system in [`theme/`](theme/), built after a third-party theming app turned out not to work reliably:

- [`theme/colors.toml`](theme/colors.toml) is the single source of truth for the palette
- [`theme/templates/<app>/`](theme/templates/) holds one template per themed app — adding a new app is just adding a folder here, no code changes
- [`theme/render.py`](theme/render.py) renders every template and reloads the affected apps; `--set KEY VALUE` / `--get KEY` / `--dump` change or read the palette from a terminal
- [`theme/wallpaper.py`](theme/wallpaper.py) and [`theme/presets.py`](theme/presets.py) handle wallpaper swaps and saved palette snapshots

Day to day, none of this needs the CLI — the **theme widget** (pinned top-left) has buttons for wallpaper, colors/opacity, and presets, and calls straight into these scripts.

**SDDM** ([`sddm/aether-rice/`](sddm/aether-rice/)) shares the same palette pipeline, but needs a one-time root setup `install.sh --deps` doesn't do (the greeter runs as its own user and can't read `~/.config`):

```bash
sudo mkdir -p /usr/share/sddm/themes/aether-rice
sudo chown "$USER":"$USER" /usr/share/sddm/themes/aether-rice   # so render.py can sync it without sudo from here on
sudo mkdir -p /etc/sddm.conf.d
printf '[Theme]\nCurrent=aether-rice\n\n[X11]\nDisplayCommand=/usr/share/sddm/themes/aether-rice/Xsetup\n' | sudo tee /etc/sddm.conf.d/theme.conf
```

After that, `theme/render.py` keeps it in sync automatically — a silent no-op on a machine that skipped this setup, not an error. See [implementation notes](docs/notes.md#theming) for the Qt-layer/GTK3 gotchas, the SDDM multi-monitor/dropdown/keyboard quirks, and why Dolphin got replaced with Thunar.

It's a blue theme (`#1793d1` accent on a dark `#1a1b26` background) built around the stock default Hyprland wallpaper.

## Lock screen

[hyprlock](https://github.com/hyprwm/hyprlock) is themed through the same template pipeline as everything else, bound to `Mod + L`. Its background is a dedicated re-encoded copy of the wallpaper (handles animated-GIF wallpapers and oversized originals that hyprlock's own loader doesn't), and animations are disabled (a GPU/driver-specific crash workaround). See [implementation notes](docs/notes.md#lock-screen) for the details.

## Peripheral widgets

Two more standalone Quickshell windows control RGB/sensor peripherals over their own daemons. Both are entirely optional and hardware-specific — each hides itself if its daemon isn't reachable, rather than erroring:

- **Mouse** ([`MouseWidget.qml`](quickshell/default/MouseWidget.qml)) — battery, DPI, poll rate, idle timeout, low-battery threshold, for a Razer Viper V3 Pro over [OpenRazer](https://openrazer.github.io/). One-time setup (needs a real reboot after): `sudo pacman -S openrazer-daemon openrazer-driver-dkms python-openrazer && sudo gpasswd -a "$USER" openrazer`
- **RGB** ([`RGBWidget.qml`](quickshell/default/RGBWidget.qml)) — per-device mode/color/speed/brightness for RAM, GPU, and mainboard RGB via [OpenRGB](https://openrgb.org/), plus a "sync all to accent" button. Setup: `sudo pacman -S openrgb i2c-tools && sudo modprobe i2c-dev && yay -S python-openrgb`

See [implementation notes](docs/notes.md#peripheral-widgets) for hardware quirks on both.

## Hotkeys

`Mod` = <kbd>Super</kbd>.

### Apps

| Key | Action |
|---|---|
| `Mod + Return` | Terminal (Kitty) |
| `Mod + W` | Browser (Zen) |
| `Mod + N` | File manager (Thunar) |
| `Mod + Space` | App launcher (Rofi) |
| `Mod + Shift + P` | Spotify |
| `Mod + Shift + C` | Discord |
| `Mod + Shift + S` | Steam |
| `Mod + Shift + T` | btop (in terminal) |
| `Mod + Alt + C` | Qalculate |
| `Mod + C` | Clipboard history (cliphist + Rofi) |

### Bar

| Key | Action |
|---|---|
| `Mod + Shift + A` | Toggle the window switcher dropdown |
| `Mod + Shift + H` | Toggle the keybinds panel (also reachable via the taskbar-mode help button) |

### Windows

| Key | Action |
|---|---|
| `Mod + Q` | Close active window |
| `Mod + Shift + E` | Exit Hyprland |
| `Mod + L` | Lock screen |
| `Mod + F` | Toggle fullscreen |
| `Mod + V` | Toggle floating |
| `Mod + P` | Toggle pseudotiling |
| `Mod + ← / → / K / J` | Move focus (left/right/up/down) |
| `Mod + Shift + ← / → / ↑ / ↓` | Move window |
| `Mod + Ctrl + H / L / K / J` | Resize active window |
| `Mod + LMB` drag | Move window |
| `Mod + RMB` drag | Resize window |

### Workspaces

| Key | Action |
|---|---|
| `Mod + 1` … `Mod + 9` | Switch to workspace 1–9 |
| `Mod + Shift + 1` … `Mod + Shift + 9` | Move window to workspace 1–9 |
| `Mod + Scroll` | Next/previous workspace |

### Screenshots

| Key | Action |
|---|---|
| `Print` | Region screenshot → clipboard |
| `Shift + Print` | Region screenshot → `~/Pictures/Screenshots/` |

### Media / audio / brightness

| Key | Action |
|---|---|
| `XF86AudioRaiseVolume` / `LowerVolume` | Volume up/down |
| `XF86AudioMute` | Mute |
| `XF86AudioMicMute` | Mute mic |
| `XF86MonBrightnessUp` / `Down` | Brightness up/down |
| `XF86AudioPlay` / `Next` / `Prev` | Media playback control |

## Requirements

This is an Arch + Hyprland rice — everything needed is a plain `pacman` package (`sudo pacman -S --needed ...`, see the full list and `apt`/`dnf` best-effort equivalents in [`docs/requirements.md`](docs/requirements.md)). The mouse and RGB widgets need extra one-time setup beyond a package install — see Peripheral widgets above.

## Hardware

Everything here runs on any hardware — Hyprland falls back to sane defaults and the bar degrades gracefully (missing pills, `NA` values) for anything that doesn't match. A handful of settings are hardcoded to *my* exact hardware (CPU sensor name, monitor EDIDs, keyboard layout, …) and need a one-line edit on different hardware — see [`docs/hardware.md`](docs/hardware.md) for exactly what and where.

## License

Public domain, see [UNLICENSE](UNLICENSE).

## Layout

```
hypr/        Hyprland config (hyprland.lua, the only format Hyprland loads since 0.57) + wallpaper.png + cursor/ (cursor theme source)
quickshell/  The bar (Bar.qml + helper QML components + scripts/) + ThemeWidget.qml (theming
             widget) + MouseWidget.qml/RGBWidget.qml (peripheral widgets, see above)
rofi/        Launcher config + theme
kitty/       Terminal config + theme
mako/        Notification daemon config (colors.ini generated by theme/render.py)
theme/       Palette source (colors.toml), per-app templates, render.py + wallpaper.py + presets.py
btop/        System monitor config
qt6ct/ nwg-look/ gtk-3.0/   Qt/GTK theming
sddm/        Login screen theme (Main.qml, theme.conf generated by theme/render.py) - see Theming
docs/        Implementation notes, requirements, and hardware specifics too detailed for the README itself
```
