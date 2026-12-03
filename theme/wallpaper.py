#!/usr/bin/env python3
"""Manages the desktop wallpaper (~/.config/hypr/wallpaper.png, loaded by swaybg/awww).

  wallpaper.py list             JSON array of previously used wallpapers (newest first),
                                 each {id, path, added, current}; "path" is directly usable
                                 as a QML Image source
  wallpaper.py apply <path>     archive the current wallpaper, make <path> the new one
  wallpaper.py pick             open a native file picker, then apply the chosen file
  wallpaper.py remove <id>      delete one archived wallpaper (refuses the current one)
  wallpaper.py wpe-list         JSON array of installed Wallpaper Engine Workshop items,
                                 each {id, title, type, preview, current}
  wallpaper.py wpe-apply <id>   switch to Wallpaper Engine, playing Workshop item <id>
  wallpaper.py wpe-volume <0-100>  set Wallpaper Engine's audio volume, restarting it if active
  wallpaper.py wpe-fallback <0|1>  1 (default): on every switch, leave the previous
                                 linux-wallpaperengine process running instead of killing it,
                                 so its stacked background layer stays visible as a fallback
                                 while the new backend loads, instead of showing gray/black.
                                 0: hard-kill (-9) the old process immediately on switch instead.
  wallpaper.py mode             JSON {mode: "file"|"wpe", wpe_id, wpe_volume, wpe_fallback} -
                                 current backend
  wallpaper.py start            (re)start whichever daemon the current mode needs,
                                 without touching it - called on Hyprland startup

The picker button in the ThemeWidget calls "list"/"wpe-list" to fill its two galleries,
"pick" for "choose a new file", and "apply"/"wpe-apply" when a gallery entry is clicked -
these also switch "mode" (see below) to match whichever gallery was clicked.

Static images go through swaybg, same as always. An animated GIF needs an actual
compositing daemon instead - swaybg only ever shows one frame - so those go through
awww (already installed; a swww-like wlroots wallpaper daemon that also does gifs).
Which one applies is decided by sniffing the file's magic bytes, not its extension:
ACTIVE is always literally named wallpaper.png regardless of the real format inside
(pre-existing, swaybg/Qt image loading both sniff content anyway), so a fixed ".gif"
check on that path would never match.

Wallpaper Engine mode plays a Steam Workshop item (431960) via the linux-wallpaperengine
backend instead of swaybg/awww. It's a live, long-running renderer (same idea as swaybg),
so switching modes means killing whichever of the three (swaybg/awww-daemon/
linux-wallpaperengine) was running and starting the other. The sddm greeter and hyprlock
can't run that renderer themselves, so while in wpe mode ACTIVE is kept pointed at the
Workshop item's own preview image instead of a real wallpaper file - it's just a stand-in
for those two static consumers, never archived into the file gallery (see cmd_apply).

By default (wpe_fallback=1, see wpe-fallback above), switching away from a Workshop item
does NOT kill its linux-wallpaperengine process - it keeps rendering, just stacked below
whatever backend starts next (same wlr-layer-shell "background" layer, later-mapped surface
on top, see restart_wallpaper_daemon). This is intentional: the new backend (especially a
"web"/CEF Workshop item, or swaybg's own startup) takes a moment to actually paint its first
frame, and leaving the old one alive means that gap shows the previous wallpaper instead of
gray/black. The tradeoff is that switching between Workshop items repeatedly piles up more
of these lingering processes over time (each still using CPU/GPU) - wpe-fallback 0 trades
that away for an immediate, clean kill on every switch instead.
"""
import hashlib
import json
import os
import shutil
import subprocess
import sys
import time

import render

ACTIVE = os.path.expanduser("~/.config/hypr/wallpaper.png")
ARCHIVE = os.path.expanduser("~/.local/share/quickshell/wallpapers")
MANIFEST = os.path.join(ARCHIVE, "manifest.json")
STATE = os.path.join(ARCHIVE, "wpe_state.json")
WORKSHOP_DIR = os.path.expanduser("~/.local/share/Steam/steamapps/workshop/content/431960")


def is_gif(path):
    try:
        with open(path, "rb") as f:
            return f.read(6) in (b"GIF87a", b"GIF89a")
    except OSError:
        return False


def load_manifest():
    try:
        return json.load(open(MANIFEST))
    except (OSError, json.JSONDecodeError):
        return []


def save_manifest(entries):
    os.makedirs(ARCHIVE, exist_ok=True)
    json.dump(entries, open(MANIFEST, "w"), indent=1)


def load_state():
    try:
        return json.load(open(STATE))
    except (OSError, json.JSONDecodeError):
        return {"mode": "file"}


def save_state(state):
    os.makedirs(ARCHIVE, exist_ok=True)
    json.dump(state, open(STATE, "w"))


def monitor_names():
    try:
        out = subprocess.run(["hyprctl", "monitors", "-j"], capture_output=True, text=True, timeout=3)
        return [m["name"] for m in json.loads(out.stdout)]
    except Exception:
        return []


def wpe_items():
    """Scans the Workshop content dir, reading each item's project.json for its
    title/type/preview. utf-8-sig since some of these were authored on Windows and
    carry a BOM."""
    items = []
    if not os.path.isdir(WORKSHOP_DIR):
        return items
    for entry in sorted(os.listdir(WORKSHOP_DIR)):
        proj = os.path.join(WORKSHOP_DIR, entry, "project.json")
        try:
            with open(proj, encoding="utf-8-sig") as f:
                d = json.load(f)
        except (OSError, json.JSONDecodeError):
            continue
        preview_name = d.get("preview")
        preview = os.path.join(WORKSHOP_DIR, entry, preview_name) if preview_name else None
        if preview and not os.path.isfile(preview):
            preview = None
        items.append({
            "id": entry,
            "title": d.get("title") or entry,
            "type": (d.get("type") or "").lower(),
            "preview": preview,
        })
    return items


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def archive_current(entries):
    """Copies the currently active wallpaper into the archive, if it isn't there already."""
    if not os.path.isfile(ACTIVE):
        return
    digest = sha256(ACTIVE)
    if any(e["sha256"] == digest for e in entries):
        return
    os.makedirs(ARCHIVE, exist_ok=True)
    next_id = max([e["id"] for e in entries], default=0) + 1
    ext = ".gif" if is_gif(ACTIVE) else (os.path.splitext(ACTIVE)[1] or ".png")
    dest = os.path.join(ARCHIVE, f"{next_id:04d}{ext}")
    shutil.copy2(ACTIVE, dest)
    entries.append({"id": next_id, "file": os.path.basename(dest), "sha256": digest,
                    "added": time.strftime("%Y-%m-%d %H:%M")})


def restart_wallpaper_daemon():
    state = load_state()
    keep_old_wpe = state.get("wpe_fallback", True)

    def kill_wpe():
        # See the module docstring: by default we deliberately don't kill the old
        # linux-wallpaperengine process at all, so it lingers as a fallback background.
        if not keep_old_wpe:
            subprocess.run(["pkill", "-9", "-f", "linux-wallpaperengine"], check=False, capture_output=True)

    if state.get("mode") == "wpe" and state.get("wpe_id"):
        subprocess.run(["pkill", "-x", "awww-daemon"], check=False, capture_output=True)
        subprocess.run(["pkill", "-x", "swaybg"], check=False, capture_output=True)
        kill_wpe()
        screens = monitor_names()
        # Default layer is "bottom" - same wlr-layer-shell tier as the desktop widgets
        # (RGB/mouse/theme), which get mapped first at session start. A layer surface
        # mapped later stacks on top of earlier ones in the same tier, so without this
        # the wallpaper covers them. "background" sits strictly below that tier instead.
        # --noautomute: the engine mutes its own wallpaper audio by default as soon as
        # any other app produces sound (Spotify, Discord, a game, ...) - the stream stays
        # unmuted and at full volume the whole time, it just writes silence, so this is
        # otherwise invisible from the PipeWire/Pulse side.
        volume = state.get("wpe_volume", 100)
        cmd = ["linux-wallpaperengine", "--layer", "background", "--noautomute",
               "--volume", str(volume)]
        if screens:
            # --screen-span treats every listed screen as one shared canvas (the image
            # continues from one monitor onto the next, grey past its edge if the
            # combined aspect doesn't match) - not what swaybg does today. A --screen-root
            # per screen gives each one its own independently-scaled copy instead, same
            # wallpaper duplicated on every monitor like swaybg already does.
            for screen in screens:
                cmd += ["--scaling", "fill", "--screen-root", screen, "--bg", state["wpe_id"]]
        else:
            cmd += [state["wpe_id"]]
        env = os.environ.copy()
        # Upstream bug (Almamu/linux-wallpaperengine#628): libc loads before libcef in
        # the default link order, so libcef's own close() interposer can't find a real
        # close() via dlsym(RTLD_NEXT, ...) and aborts - but only for "web" (CEF/HTML)
        # Workshop items; scene/video ones never touch CEF and are unaffected either way.
        # Preloading libcef.so first fixes the symbol lookup. Skipped if that path doesn't
        # exist - e.g. a non-AUR install - rather than breaking scene/video wallpapers too.
        libcef = "/opt/linux-wallpaperengine/libcef.so"
        if os.path.isfile(libcef):
            env["LD_PRELOAD"] = libcef
        subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                          start_new_session=True, env=env)
    elif is_gif(ACTIVE):
        kill_wpe()
        subprocess.run(["pkill", "-x", "swaybg"], check=False, capture_output=True)
        if subprocess.run(["awww", "query"], capture_output=True, timeout=2).returncode != 0:
            subprocess.Popen(["awww-daemon"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                              start_new_session=True)
            for _ in range(20):  # wait for the daemon's socket, up to ~2s
                time.sleep(0.1)
                if subprocess.run(["awww", "query"], capture_output=True, timeout=2).returncode == 0:
                    break
            time.sleep(0.3)  # query succeeding doesn't mean it's ready for `img` yet
        # --transition-step 255 for an instant switch, same end result as
        # --transition-type none - but "none" takes a code path in awww that also kills
        # the render loop driving GIF frame advancement, leaving it stuck on one frame.
        subprocess.run(["awww", "img", ACTIVE, "--resize", "crop", "--transition-step", "255"],
                        check=False, capture_output=True, timeout=10)
    else:
        kill_wpe()
        subprocess.run(["pkill", "-x", "awww-daemon"], check=False, capture_output=True)
        subprocess.run(["pkill", "-x", "swaybg"], check=False, capture_output=True)
        subprocess.Popen(["swaybg", "-i", ACTIVE, "-m", "fill"],
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                          start_new_session=True)
    render.sync_sddm_theme()  # wallpaper.py never calls render.py, so this doesn't
                              # happen automatically otherwise - the login screen's
                              # background would just keep showing whatever it last was.
    render.render_lock_wallpaper()  # same reasoning, for hyprlock's background


def cmd_list():
    entries = load_manifest()
    current = sha256(ACTIVE) if os.path.isfile(ACTIVE) else None
    out = [{"id": e["id"], "path": os.path.join(ARCHIVE, e["file"]), "added": e["added"],
           "current": e["sha256"] == current} for e in entries]
    out.sort(key=lambda e: -e["id"])
    print(json.dumps(out))


def cmd_apply(path):
    path = os.path.expanduser(path)
    if not os.path.isfile(path):
        sys.exit(f"wallpaper.py: no such file: {path}")
    entries = load_manifest()
    state = load_state()
    # ACTIVE is a Workshop preview stand-in while in wpe mode, not a real picked
    # wallpaper - archiving it would pollute the file gallery with WPE thumbnails.
    if state.get("mode") != "wpe":
        archive_current(entries)
    shutil.copy2(path, ACTIVE)
    save_manifest(entries)
    # Mutate the loaded state rather than replacing it outright - a fresh dict here would
    # silently drop wpe_volume/wpe_fallback, reverting them to their defaults on every switch.
    state["mode"] = "file"
    state.pop("wpe_id", None)
    save_state(state)
    restart_wallpaper_daemon()


def cmd_pick():
    result = subprocess.run(
        ["zenity", "--file-selection", "--title=Wallpaper wählen",
         "--file-filter=Images | *.png *.jpg *.jpeg *.webp *.bmp *.gif"],
        capture_output=True, text=True)
    path = result.stdout.strip()
    if result.returncode != 0 or not path:
        return  # cancelled
    cmd_apply(path)


def cmd_remove(id_str):
    wanted = int(id_str)
    entries = load_manifest()
    current = sha256(ACTIVE) if os.path.isfile(ACTIVE) else None
    match = next((e for e in entries if e["id"] == wanted), None)
    if match is None:
        sys.exit(f"wallpaper.py: no archived wallpaper with id {wanted}")
    if match["sha256"] == current:
        sys.exit("wallpaper.py: refusing to remove the currently active wallpaper")
    os.remove(os.path.join(ARCHIVE, match["file"]))
    save_manifest([e for e in entries if e["id"] != wanted])


def cmd_wpe_list():
    state = load_state()
    current_id = state.get("wpe_id") if state.get("mode") == "wpe" else None
    items = wpe_items()
    for it in items:
        it["current"] = it["id"] == current_id
    print(json.dumps(items))


def cmd_wpe_apply(wpe_id):
    item = next((i for i in wpe_items() if i["id"] == wpe_id), None)
    if item is None:
        sys.exit(f"wallpaper.py: no Workshop item with id {wpe_id}")
    state = load_state()
    state["mode"] = "wpe"
    state["wpe_id"] = wpe_id
    save_state(state)
    if item["preview"]:
        shutil.copy2(item["preview"], ACTIVE)  # sddm/hyprlock stand-in, see module docstring
    restart_wallpaper_daemon()


def cmd_wpe_volume(value_str):
    try:
        volume = max(0, min(100, int(value_str)))
    except ValueError:
        sys.exit(f"wallpaper.py: invalid volume {value_str!r}")
    state = load_state()
    state["wpe_volume"] = volume
    save_state(state)
    if state.get("mode") == "wpe" and state.get("wpe_id"):
        restart_wallpaper_daemon()


def cmd_wpe_fallback(value_str):
    state = load_state()
    state["wpe_fallback"] = value_str == "1"
    save_state(state)


def cmd_mode():
    state = load_state()
    state.setdefault("wpe_volume", 100)
    state.setdefault("wpe_fallback", True)
    print(json.dumps(state))


def cmd_start():
    state = load_state()
    if state.get("mode") == "wpe" and state.get("wpe_id"):
        restart_wallpaper_daemon()
    elif os.path.isfile(ACTIVE):
        restart_wallpaper_daemon()


def main():
    args = sys.argv[1:]
    if args[:1] == ["list"]:
        cmd_list()
    elif args[:1] == ["apply"] and len(args) == 2:
        cmd_apply(args[1])
    elif args[:1] == ["pick"]:
        cmd_pick()
    elif args[:1] == ["remove"] and len(args) == 2:
        cmd_remove(args[1])
    elif args[:1] == ["wpe-list"]:
        cmd_wpe_list()
    elif args[:1] == ["wpe-apply"] and len(args) == 2:
        cmd_wpe_apply(args[1])
    elif args[:1] == ["wpe-volume"] and len(args) == 2:
        cmd_wpe_volume(args[1])
    elif args[:1] == ["wpe-fallback"] and len(args) == 2:
        cmd_wpe_fallback(args[1])
    elif args[:1] == ["mode"]:
        cmd_mode()
    elif args[:1] == ["start"]:
        cmd_start()
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
