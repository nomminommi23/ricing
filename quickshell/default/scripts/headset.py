#!/usr/bin/env python3
"""Reads/controls the Audeze Maxwell via headsetcontrol.

  headset.py status                   JSON: battery + chatmix + sidetone + mic mute,
                                       or {"available": false}
  headset.py set-sidetone LEVEL       mic feedback level, 0-128
  headset.py set-noise-filter LEVEL   0=off, 1=low, 2=high
  headset.py set-eq-preset N          built-in EQ preset, 0-9
  headset.py set-voice-prompt N       0/1
  headset.py set-inactive-time MIN    auto-off after N minutes, 0-90 (0=never)

Every command prints the same shape "status" does (the new state, after applying any
change) - deliberately never raises, since a traceback on stdout would break the bar's
JSON.parse of this output. {"available": false} covers headsetcontrol not being
installed, no supported device connected, and the HID call failing, alike.

noise-filter, eq-preset, voice-prompt and inactive-time are write-only on this device
(headsetcontrol's own --capabilities lists no matching "status" getter) - the widget
tracks what it last asked for instead of reading these back from the device.
"""
import json
import subprocess
import sys

BIN = "headsetcontrol"


def run(args):
    try:
        return subprocess.run([BIN] + args + ["-o", "json"],
                               capture_output=True, text=True, timeout=5)
    except Exception:
        return None


def status_json():
    proc = run(["-b", "-m", "--microphone-mute-status"])
    if proc is None:
        return {"available": False}
    data = json.loads(proc.stdout)
    devices = data.get("devices") or []
    if not devices or devices[0].get("status") != "success":
        return {"available": False}
    d = devices[0]
    battery = d.get("battery", {})
    sidetone = d.get("sidetone", {})
    return {
        "available": True,
        "name": d.get("device", ""),
        "pct": battery.get("level", 0),
        "charging": battery.get("status") == "BATTERY_CHARGING",
        "chatmix": d.get("chatmix", 64),
        "sidetone": sidetone.get("level", 0),
        "mic_muted": bool(d.get("mic_muted", 0)),
    }


def main():
    args = sys.argv[1:]
    try:
        if args[:1] == ["set-sidetone"]:
            run(["-s", args[1]])
        elif args[:1] == ["set-noise-filter"]:
            run(["--noise-filter", args[1]])
        elif args[:1] == ["set-eq-preset"]:
            run(["-p", args[1]])
        elif args[:1] == ["set-voice-prompt"]:
            run(["-v", args[1]])
        elif args[:1] == ["set-inactive-time"]:
            run(["-i", args[1]])
        elif args[:1] != ["status"] and args:
            sys.exit(__doc__)
        print(json.dumps(status_json()))
    except Exception:
        print(json.dumps({"available": False}))


if __name__ == "__main__":
    main()
