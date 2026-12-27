#!/usr/bin/env python3
"""Renders theme/colors.toml into every app's real config, replacing the aether GUI app.

  render.py            re-render every template from the current palette and reload apps
  render.py --no-reload  same, but skip reloading apps (used right after --set, which reloads itself)
  render.py --dump      print every color as JSON (used by ThemeWidget.qml)
  render.py --get KEY   print one color (e.g. for shell scripts)
  render.py --set KEY VALUE [KEY VALUE ...]   change one or more colors/opacities in colors.toml, re-render, reload

Templates live in theme/templates/<app>/{config.json,template}: config.json names the
template file and the destination it gets rendered to (~ expanded). Placeholders in a
template are {key}, {key.strip} (hex without '#'), {key.rgb} ("r,g,b" decimal, no
alpha - what KDE's kdeglobals/*.colors files use), or {key.rgba:ALPHA}.
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tomllib

import icon_theme

HERE = os.path.dirname(os.path.abspath(__file__))
COLORS = os.path.join(HERE, "colors.toml")
TEMPLATES = os.path.join(HERE, "templates")

SDDM_THEME_SRC = os.path.expanduser("~/.config/sddm/aether-rice")
SDDM_THEME_DEST = "/usr/share/sddm/themes/aether-rice"
WALLPAPER = os.path.expanduser("~/.config/hypr/wallpaper.png")
LOCK_WALLPAPER = os.path.expanduser("~/.config/hypr/lockscreen-wallpaper.jpg")

PLACEHOLDER = re.compile(r"\{([a-zA-Z0-9_]+)(?:\.([a-zA-Z0-9_]+))?(?::([^}]+))?\}")


def load_colors():
    with open(COLORS, "rb") as f:
        return tomllib.load(f)


def hex_to_rgb(hex_color):
    h = hex_color.lstrip("#")
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


def substitute(text, colors):
    def repl(m):
        key, fmt, arg = m.group(1), m.group(2), m.group(3)
        if key == "home":
            # Not a palette color - always available, for templates (qt6ct.conf) that
            # need an absolute path baked in. Without this, that path would hardcode
            # whoever last ran render.py's home directory into the template output,
            # breaking it for any other user with their own copy of this repo.
            value = os.path.expanduser("~")
        elif key not in colors:
            sys.exit(f"render.py: unknown color key '{key}' in template")
        else:
            value = colors[key]
        if fmt is None:
            return str(value)
        if not isinstance(value, str):
            sys.exit(f"render.py: '.{fmt}' needs a #rrggbb color, '{key}' is {value!r}")
        if fmt == "strip":
            return value.lstrip("#")
        if fmt == "rgba":
            r, g, b = hex_to_rgb(value)
            return f"rgba({r}, {g}, {b}, {arg})"
        if fmt == "rgb":
            r, g, b = hex_to_rgb(value)
            return f"{r},{g},{b}"
        if fmt == "hexa":
            # hyprlock's hyprlang-based config only reliably parses the hex color form
            # (rgba(RRGGBBAA), no commas, alpha as a hex byte) - the CSS-decimal .rgba
            # above silently produces the wrong syntax there.
            alpha_byte = format(round(max(0.0, min(1.0, float(arg))) * 255), "02x")
            return value.lstrip("#") + alpha_byte
        sys.exit(f"render.py: unknown placeholder format '.{fmt}' in template")
    return PLACEHOLDER.sub(repl, text)


def render_all(colors):
    for app in sorted(os.listdir(TEMPLATES)):
        app_dir = os.path.join(TEMPLATES, app)
        cfg_path = os.path.join(app_dir, "config.json")
        if not os.path.isfile(cfg_path):
            continue
        cfg = json.load(open(cfg_path))
        template = open(os.path.join(app_dir, cfg["template"])).read()
        dest = os.path.expanduser(cfg["destination"])
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        open(dest, "w").write(substitute(template, colors))
        print(f"rendered {app} -> {dest}")
    icon_theme.render(colors)
    print(f"rendered gtk3-icons -> {icon_theme.DEST_THEME}")
    sync_sddm_theme()
    render_lock_wallpaper()


def render_lock_wallpaper():
    """Re-encodes the active wallpaper into a small, guaranteed-real JPEG for hyprlock.

    hyprlock's own background path loader doesn't survive everything the wallpaper
    picker allows here: a GIF saved under a .png name (ffmpeg content-sniffs the real
    format regardless of the name, confirmed directly), or a multi-thousand-pixel
    original. -frames:v 1 takes a single frame from either a still image or a GIF, and
    the scale filter caps the output size instead of handing hyprlock whatever the
    original happens to be.
    """
    if not os.path.isfile(WALLPAPER):
        return
    subprocess.run([
        "ffmpeg", "-y", "-i", WALLPAPER, "-frames:v", "1",
        "-vf", "scale='min(2560,iw)':'min(1440,ih)':force_original_aspect_ratio=decrease",
        LOCK_WALLPAPER,
    ], check=False, capture_output=True, timeout=15)
    print(f"rendered lockscreen-wallpaper -> {LOCK_WALLPAPER}")


def sync_sddm_theme():
    """Copies the wallpaper into the SDDM theme dir, then mirrors that whole (small)
    dir to /usr/share/sddm/themes/aether-rice - the greeter can't read anything under
    ~/.config (it runs as its own user, and $HOME is 700), so this is the live copy it
    actually loads. No sudo here: /usr/share/sddm/themes/aether-rice is set up once
    (see README) with its ownership handed to this user, specifically so this can run
    on every render like everything else. A no-op, not an error, if that hasn't been
    done yet - the theme link just won't be enabled until it has.
    """
    if not os.path.isdir(SDDM_THEME_SRC):
        return
    if os.path.isfile(WALLPAPER):
        shutil.copy2(WALLPAPER, os.path.join(SDDM_THEME_SRC, "wallpaper.png"))
    if not os.path.isdir(SDDM_THEME_DEST) or not os.access(SDDM_THEME_DEST, os.W_OK):
        return
    for name in os.listdir(SDDM_THEME_SRC):
        shutil.copy2(os.path.join(SDDM_THEME_SRC, name), os.path.join(SDDM_THEME_DEST, name))
    print(f"synced sddm theme -> {SDDM_THEME_DEST}")


def reload_apps():
    subprocess.run(["hyprctl", "reload"], check=False, capture_output=True)
    subprocess.run(["makoctl", "reload"], check=False, capture_output=True)
    subprocess.run(["pkill", "--signal", "USR1", "-x", "kitty"], check=False, capture_output=True)
    # Best-effort: tell the running shell (bar + each standalone widget, all separate IPC
    # targets since they're all separate top-level QML components) to re-fetch the
    # palette, for the bits of it (pill/popup/bar/widget opacity) that only live in QML,
    # not another app's config file. A no-op if quickshell isn't running.
    for target in ("theme", "theme-widget", "rgb-widget", "mouse-widget", "headset-widget", "server-dashboard"):
        subprocess.run(["quickshell", "-c", "default", "ipc", "call", target, "changed"],
                        check=False, capture_output=True, timeout=3)
    # Best-effort: nudge already-running KDE/Qt apps (Dolphin, etc.) to re-read kdeglobals.
    # Not every app listens for this, so a restart is still the reliable way to see it.
    subprocess.run(["dbus-send", "--type=signal", "/KGlobalSettings",
                    "org.kde.KGlobalSettings.notifyChange", "int32:0", "int32:0"],
                    check=False, capture_output=True, timeout=3)


def set_colors(pairs):
    colors = load_colors()
    text = open(COLORS).read()
    for key, value in pairs:
        if key not in colors:
            sys.exit(f"render.py: unknown color key '{key}'")
        if isinstance(colors[key], str):
            if not re.fullmatch(r"#[0-9a-fA-F]{6}", value):
                sys.exit(f"render.py: '{value}' is not a #rrggbb color")
            literal = f'"{value.lower()}"'
            pattern = r'"#[0-9a-fA-F]{6}"'
        else:
            try:
                v = float(value)
            except ValueError:
                sys.exit(f"render.py: '{value}' is not a number (expected 0-1, for '{key}')")
            if not 0 <= v <= 1:
                sys.exit(f"render.py: '{value}' is out of range (expected 0-1, for '{key}')")
            literal = repr(v)
            pattern = r"[0-9]*\.?[0-9]+"
        new_text, n = re.subn(rf"(?m)^{re.escape(key)}\s*=\s*{pattern}",
                              f"{key} = {literal}", text)
        if n != 1:
            sys.exit(f"render.py: could not find a single '{key} = ...' line to replace")
        text = new_text
    open(COLORS, "w").write(text)


def main():
    args = sys.argv[1:]
    if args[:1] == ["--dump"]:
        print(json.dumps(load_colors()))
        return
    if args[:1] == ["--get"]:
        colors = load_colors()
        key = args[1]
        if key not in colors:
            sys.exit(f"render.py: unknown color key '{key}'")
        print(colors[key])
        return
    if args[:1] == ["--set"]:
        rest = args[1:]
        if len(rest) % 2 != 0 or not rest:
            sys.exit("usage: render.py --set KEY VALUE [KEY VALUE ...]")
        pairs = list(zip(rest[0::2], rest[1::2]))
        set_colors(pairs)
        render_all(load_colors())
        reload_apps()
        return
    render_all(load_colors())
    if "--no-reload" not in args:
        reload_apps()


if __name__ == "__main__":
    main()
