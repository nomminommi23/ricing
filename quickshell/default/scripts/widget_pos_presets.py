#!/usr/bin/env python3
"""Named snapshots of widget-positions.json (drag-to-reposition overrides for the
standalone corner widgets) - save, load, delete. Mirrors theme/presets.py's shape and
commands exactly, just for layout instead of color.

  widget_pos_presets.py list             JSON array of saved presets: [{name, current}, ...]
  widget_pos_presets.py default          JSON of the built-in Default baseline (= no
                                          overrides, every widget on its auto layout)
                                          + whether it's currently active
  widget_pos_presets.py save <name>      snapshot the current widget-positions.json
                                          under <name> (overwrites if it exists)
  widget_pos_presets.py load <name>      apply a saved preset (or "Default") as the live
                                          widget-positions.json, then tell every running
                                          widget to reload its position
  widget_pos_presets.py delete <name>    remove a saved preset ("Default" can't be deleted)

Presets are per-machine user data, not project config, so - like theme/presets.py's own
store - they live outside the dotfiles repo, in ~/.local/share/quickshell/.
"""
import json
import os
import re
import subprocess
import sys

LIVE = os.path.expanduser("~/.config/quickshell/default/widget-positions.json")
STORE = os.path.expanduser("~/.local/share/quickshell/widget-position-presets")
NAME_RE = re.compile(r"^[A-Za-z0-9 _-]{1,40}$")

DEFAULT_NAME = "Default"
WIDGETS = ("mouse-widget", "rgb-widget", "headset-widget", "theme-widget")


def validate_name(name):
    if name == DEFAULT_NAME:
        sys.exit("widget_pos_presets.py: 'Default' is built in, can't save/delete over it")
    if not NAME_RE.match(name):
        sys.exit("widget_pos_presets.py: preset names may only use letters, digits, spaces, "
                 "'-' and '_' (max 40 characters)")


def path_for(name):
    return os.path.join(STORE, f"{name}.json")


def load_live():
    try:
        return json.load(open(LIVE))
    except Exception:
        return {}


def save_live(data):
    os.makedirs(os.path.dirname(LIVE), exist_ok=True)
    json.dump(data, open(LIVE, "w"))


def list_names():
    if not os.path.isdir(STORE):
        return []
    return sorted(f[:-5] for f in os.listdir(STORE) if f.endswith(".json"))


def load_preset(name):
    try:
        return json.load(open(path_for(name)))
    except OSError:
        sys.exit(f"widget_pos_presets.py: no preset named '{name}'")


def cmd_list():
    current = load_live()
    out = [{"name": n, "current": load_preset(n) == current} for n in list_names()]
    print(json.dumps(out))


def cmd_default():
    current = load_live()
    print(json.dumps({"name": DEFAULT_NAME, "current": current == {}}))


def cmd_save(name):
    validate_name(name)
    os.makedirs(STORE, exist_ok=True)
    json.dump(load_live(), open(path_for(name), "w"), indent=1)


def cmd_load(name):
    data = {} if name == DEFAULT_NAME else load_preset(name)
    save_live(data)
    # Best-effort: tell every running widget to re-fetch its position from the file
    # just written - a no-op for any widget not currently running.
    for target in WIDGETS:
        subprocess.run(["quickshell", "-c", "default", "ipc", "call", target, "reloadPosition"],
                        check=False, capture_output=True, timeout=3)


def cmd_delete(name):
    validate_name(name)
    path = path_for(name)
    if not os.path.isfile(path):
        sys.exit(f"widget_pos_presets.py: no preset named '{name}'")
    os.remove(path)


def main():
    args = sys.argv[1:]
    if args[:1] == ["list"] and len(args) == 1:
        cmd_list()
    elif args[:1] == ["default"] and len(args) == 1:
        cmd_default()
    elif args[:1] == ["save"] and len(args) == 2:
        cmd_save(args[1])
    elif args[:1] == ["load"] and len(args) == 2:
        cmd_load(args[1])
    elif args[:1] == ["delete"] and len(args) == 2:
        cmd_delete(args[1])
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
