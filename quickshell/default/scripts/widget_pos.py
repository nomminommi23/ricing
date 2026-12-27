#!/usr/bin/env python3
"""Reads/writes custom widget positions - margins.left/top overrides for the
standalone corner widgets (MouseWidget/RGBWidget/HeadsetWidget and friends), shared by
any widget's "drag to reposition" button so each one doesn't need its own store.

  widget_pos.py get                 JSON: {"<widget-key>": {"left": N, "top": N}, ...},
                                     or {} if the file doesn't exist yet / is invalid
  widget_pos.py set KEY LEFT TOP    merge-write one widget's position
  widget_pos.py clear KEY           drop one widget's override (back to auto layout)

Both set/clear print the same shape `get` does, after applying the change. Never
raises - a parse error on either side would break the bar's JSON.parse of this output,
so a missing/corrupt file is just treated as "no custom positions yet".
"""
import json
import sys
from pathlib import Path

PATH = Path.home() / ".config/quickshell/default/widget-positions.json"


def load():
    try:
        return json.loads(PATH.read_text())
    except Exception:
        return {}


def save(data):
    try:
        PATH.parent.mkdir(parents=True, exist_ok=True)
        PATH.write_text(json.dumps(data))
    except Exception:
        pass


def main():
    args = sys.argv[1:]
    data = load()
    try:
        if args[:1] == ["set"] and len(args) == 4:
            key, left, top = args[1], int(args[2]), int(args[3])
            data[key] = {"left": left, "top": top}
            save(data)
        elif args[:1] == ["clear"] and len(args) == 2:
            data.pop(args[1], None)
            save(data)
        elif args[:1] != ["get"]:
            sys.exit(__doc__)
    except Exception:
        pass
    print(json.dumps(data))


if __name__ == "__main__":
    main()
