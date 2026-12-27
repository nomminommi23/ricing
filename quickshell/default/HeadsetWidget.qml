import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland

// Standalone widget (independent of Bar.qml, same pattern as MouseWidget.qml/
// RGBWidget.qml), top-left corner, right of RGBWidget's icon. Click opens Audeze
// Maxwell controls (sidetone/noise filter/EQ preset/voice prompts/auto-off) via
// headsetcontrol - hidden entirely if no supported headset is found, so it's a no-op
// on a machine without one or without headsetcontrol installed.
PanelWindow {
    id: widget
    screen: Quickshell.screens.find(function (s) { return s.name === "DP-1" }) || Quickshell.screens[0]
    anchors { top: true; left: true }
    // Same row as Mouse/RGB widgets (own top:50), right of RGBWidget - see RGBWidget's
    // identical comment on why this is read live from `hyprctl layers` instead of
    // assumed: RGBWidget's own left margin already depends on MouseWidget's live width,
    // so hardcoding a sum here would silently drift out of sync with either of them.
    // Overridden entirely once a custom position has been dragged-and-saved (see
    // customLeft/customTop below) - then this auto layout is simply never consulted.
    margins {
        top: widget.effectiveTop
        left: widget.effectiveLeft
    }
    // Exposed so the settings popup below can follow this widget to wherever it
    // actually is (auto layout or dragged) instead of a fixed spot on the screen.
    readonly property int effectiveTop: widget.customTop >= 0 ? widget.customTop : 50
    readonly property int effectiveLeft: widget.customLeft >= 0 ? widget.customLeft : widget.rgbWidgetRight + 10
    implicitWidth: visible ? row.implicitWidth + 16 : 0
    implicitHeight: 34
    // Set via IPC (setHidden) while the server dashboard is open, since it's full-width
    // and would otherwise overlap this corner.
    property bool forceHidden: false
    visible: available && !widget.forceHidden
    color: "transparent"
    WlrLayershell.namespace: "headset-widget"
    WlrLayershell.layer: WlrLayer.Bottom

    readonly property bool isGerman: Qt.locale().name.startsWith("de")
    readonly property string scriptsDir: Quickshell.shellDir + "/scripts"
    readonly property string themeDir: Quickshell.env("HOME") + "/.config/theme"

    property bool settingsOpen: false

    property bool available: false
    // The widget fully hides (visible: available above) while the headset is
    // disconnected, and reappears whenever headsetcontrol answers again - re-fetch the
    // saved position each time that happens, since a reconnect was otherwise the only
    // way to end up back on the auto layout until a position profile got reloaded.
    onAvailableChanged: if (available) widget.loadPosition()
    property string deviceName: ""
    property int batteryPct: 0
    property bool charging: false
    readonly property bool batteryLow: available && !charging && batteryPct <= 20
    property int chatmix: 64
    property int sidetone: 0
    property bool micMuted: false

    // Write-only on this device (no getter in headsetcontrol) - -1 means "not set this
    // session", so no option renders as selected until the user actually picks one.
    property int noiseFilter: -1
    property int eqPreset: -1
    property int voicePrompt: -1
    property int inactiveTime: -1

    // Drag-to-reposition: -1 means "no override yet, use the auto layout above".
    // Toggled via the settings popup's "Move position" button; see the pill's
    // MouseArea below for the actual drag handling.
    property bool editMode: false
    property int customLeft: -1
    property int customTop: -1
    // Keeps a dragged widget from ever being parked fully off-screen (or straddling an
    // edge after a resolution/monitor change) - both the live drag and a position loaded
    // from disk are clamped into [edgeMargin, screen size - own size - edgeMargin].
    // See MouseWidget.qml's identical property for why this is 10.
    readonly property int edgeMargin: 10
    // See MouseWidget.qml's identical property for why this exists.
    readonly property int barHeight: 34

    function clampX(x) { return Math.max(widget.edgeMargin, Math.min(widget.screen.width - widget.implicitWidth - widget.edgeMargin, x)) }
    function clampY(y) { return Math.max(widget.edgeMargin, Math.min(widget.screen.height - widget.barHeight - widget.implicitHeight - widget.edgeMargin, y)) }

    function savePosition() {
        posSave.command = ["python3", widget.scriptsDir + "/widget_pos.py", "set", "headset-widget",
                            Math.round(widget.customLeft).toString(), Math.round(widget.customTop).toString()]
        posSave.running = true
    }

    function resetPosition() {
        widget.customLeft = -1
        widget.customTop = -1
        posClear.running = true
    }

    // Matches Bar.qml's root.palette defaults - kept separate on purpose, same reason
    // as MouseWidget's identical property.
    property var palette: ({
        accent: "#1793d1", foreground: "#c0caf5", color1: "#f7768e", color2: "#a6e3a1",
        color8: "#565f89", popup_color: "#1a1b26", widget_color: "#29344c",
    })
    property real popupOpacity: 0.90
    property real widgetOpacity: 0.14

    // RGBWidget's right edge in screen pixels - see RGBWidget's own mouseWidgetRight
    // for why this is a live query instead of a static sum. 119 is a safe
    // pre-first-poll fallback matching the normal case (Mouse + RGB both present).
    property int rgbWidgetRight: 119

    function argb(hex, alpha) {
        var a = Math.round(Math.max(0, Math.min(1, alpha)) * 255).toString(16).padStart(2, "0")
        return "#" + a + hex.toString().replace("#", "")
    }

    function applyStatus(d) {
        available = !!d.available
        if (!available) return
        deviceName = d.name
        batteryPct = d.pct
        charging = !!d.charging
        chatmix = d.chatmix
        sidetone = d.sidetone
        micMuted = !!d.mic_muted
    }

    function refreshPalette() { paletteDump.running = true }

    Process {
        id: paletteDump
        command: ["python3", widget.themeDir + "/render.py", "--dump"]
        stdout: StdioCollector { id: paletteDumpCollector }
        onExited: {
            try {
                var c = JSON.parse(paletteDumpCollector.text)
                if ("popup_opacity" in c) widget.popupOpacity = c.popup_opacity
                if ("widget_opacity" in c) widget.widgetOpacity = c.widget_opacity
                var p = {}
                for (var key in widget.palette) p[key] = (key in c) ? c[key] : widget.palette[key]
                widget.palette = p
            } catch (e) {}
        }
    }

    Process {
        id: statusProc
        command: ["python3", widget.scriptsDir + "/headset.py", "status"]
        stdout: StdioCollector { id: statusCollector }
        onExited: {
            try { widget.applyStatus(JSON.parse(statusCollector.text)) }
            catch (e) { widget.available = false }
        }
    }

    // Re-run statusProc, then apply the fresh state - shared by every set-* control in
    // the popup, same as MouseWidget, so each write is followed by a real read instead
    // of just assuming it took (this also keeps battery/sidetone/chatmix current).
    Process {
        id: setProc
        stdout: StdioCollector { id: setCollector }
        onExited: {
            try { widget.applyStatus(JSON.parse(setCollector.text)) }
            catch (e) {}
        }
    }

    function set(args) {
        setProc.command = ["python3", widget.scriptsDir + "/headset.py"].concat(args)
        setProc.running = true
    }

    // 60s, not 1s: same reasoning as MouseWidget - a headset's battery/chatmix don't
    // change fast enough to justify polling a HID device more often than that.
    Timer { interval: 300; running: true; repeat: false; onTriggered: { widget.refreshPalette(); statusProc.running = true } }
    Timer { interval: 60000; running: true; repeat: true; onTriggered: statusProc.running = true }

    Process {
        id: rgbWidgetGeom
        command: ["bash", "-c", "hyprctl layers -j 2>/dev/null | python3 -c \"import json,sys; d=json.load(sys.stdin); [print(l['x']+l['w']) for m in d.values() for lv in m.get('levels',{}).values() for l in lv if l.get('namespace')=='rgb-widget']\" 2>/dev/null | head -1"]
        stdout: StdioCollector { id: rgbWidgetGeomCollector }
        onExited: {
            var v = parseInt(rgbWidgetGeomCollector.text.trim())
            if (!isNaN(v)) widget.rgbWidgetRight = v
        }
    }

    // Two early one-shots (the second a catch-up in case RGBWidget's own geometry
    // query - which this races on every restart - hasn't resolved yet), then the same
    // 60s cadence as the battery poll, since that's the only thing that ever changes
    // what's left of this widget in the first place.
    Timer { interval: 700; running: true; repeat: false; onTriggered: rgbWidgetGeom.running = true }
    Timer { interval: 2500; running: true; repeat: false; onTriggered: rgbWidgetGeom.running = true }
    Timer { interval: 60000; running: true; repeat: true; onTriggered: rgbWidgetGeom.running = true }

    function loadPosition() { posLoad.running = true }

    Process {
        id: posLoad
        command: ["python3", widget.scriptsDir + "/widget_pos.py", "get"]
        stdout: StdioCollector { id: posLoadCollector }
        onExited: {
            widget.customLeft = -1
            widget.customTop = -1
            try {
                var p = JSON.parse(posLoadCollector.text)["headset-widget"]
                if (p) { widget.customLeft = widget.clampX(p.left); widget.customTop = widget.clampY(p.top) }
            } catch (e) {}
        }
    }
    Timer { interval: 100; running: true; repeat: false; onTriggered: widget.loadPosition() }

    Connections {
        target: widget.screen
        function onWidthChanged() { if (widget.customLeft >= 0) widget.customLeft = widget.clampX(widget.customLeft) }
        function onHeightChanged() { if (widget.customTop >= 0) widget.customTop = widget.clampY(widget.customTop) }
    }

    Process { id: posSave }
    Process {
        id: posClear
        command: ["python3", widget.scriptsDir + "/widget_pos.py", "clear", "headset-widget"]
    }

    // Without this, a color/opacity change in ThemeWidget's editor only reaches this
    // widget the next time it happens to run refreshPalette() itself - render.py's
    // reload_apps() broadcasts "changed" here too now.
    IpcHandler {
        target: "headset-widget"

        function changed(): void {
            widget.refreshPalette()
        }

        // Driven by the taskbar's single global edit-mode button (see Bar.qml), not a
        // per-widget toggle - broadcast to every draggable widget at once so you can
        // reposition any of them without hunting down each one's own settings popup.
        function setEditMode(on: string): void {
            widget.editMode = (on === "1")
        }

        function reloadPosition(): void {
            widget.loadPosition()
        }

        function setHidden(on: string): void {
            widget.forceHidden = (on === "true")
        }
    }

    Rectangle {
        anchors.fill: parent
        radius: 10
        color: (mouseArea.containsMouse || widget.settingsOpen) ? widget.palette.accent : widget.argb(widget.palette.widget_color, widget.widgetOpacity)
        border.width: widget.editMode ? 2 : 1
        border.color: widget.editMode ? widget.palette.accent : Qt.rgba(0.478, 0.635, 0.969, 0.4)

        Row {
            id: row
            anchors.centerIn: parent
            spacing: 4
            leftPadding: 4
            rightPadding: 4

            Text {
                text: "\uf025"
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 14
                color: (mouseArea.containsMouse || widget.settingsOpen) ? "#0f111a" : (widget.batteryLow ? widget.palette.color1 : widget.palette.color2)
            }
            Text {
                text: widget.batteryPct + "%"
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 13
                color: (mouseArea.containsMouse || widget.settingsOpen) ? "#0f111a" : widget.palette.foreground
            }
        }

        MouseArea {
            id: mouseArea
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: widget.editMode ? Qt.SizeAllCursor : Qt.ArrowCursor
            property real pressX: 0
            property real pressY: 0
            onPressed: (mouse) => {
                if (!widget.editMode) return
                // Seed the override from wherever the auto layout currently has it, so
                // the pill doesn't jump before the first drag of a session.
                if (widget.customLeft < 0) widget.customLeft = widget.rgbWidgetRight + 10
                if (widget.customTop < 0) widget.customTop = 50
                pressX = mouse.x
                pressY = mouse.y
            }
            onPositionChanged: (mouse) => {
                if (!widget.editMode || !pressed) return
                widget.customLeft = widget.clampX(widget.customLeft + (mouse.x - pressX))
                widget.customTop = widget.clampY(widget.customTop + (mouse.y - pressY))
            }
            onReleased: {
                if (widget.editMode) widget.savePosition()
            }
            onClicked: {
                if (widget.editMode) return
                widget.settingsOpen = !widget.settingsOpen
                if (widget.settingsOpen) { widget.refreshPalette(); statusProc.running = true }
            }
        }
    }

    LazyLoader {
        active: widget.settingsOpen

        PanelWindow {
            id: settingsWindow
            screen: widget.screen
            anchors { top: true; left: true }
            // Follows the pill wherever it currently is (auto layout or dragged),
            // clamped on-screen the same way the pill itself is.
            margins {
                left: Math.max(widget.edgeMargin, Math.min(widget.screen.width - settingsWindow.implicitWidth - widget.edgeMargin, widget.effectiveLeft))
                top: Math.max(widget.edgeMargin, Math.min(widget.screen.height - widget.barHeight - settingsWindow.implicitHeight - widget.edgeMargin, widget.effectiveTop + widget.implicitHeight + 6))
            }
            implicitWidth: 300
            implicitHeight: Math.min(settingsCol.implicitHeight + 24, widget.screen.height - 80)
            color: "transparent"
            WlrLayershell.namespace: "headset-widget-settings"
            WlrLayershell.layer: WlrLayer.Top

            HyprlandFocusGrab {
                windows: [ settingsWindow ]
                active: true
                onCleared: widget.settingsOpen = false
            }

            Rectangle {
                anchors.fill: parent
                radius: 12
                color: widget.argb(widget.palette.popup_color, widget.popupOpacity)
                border.width: 1
                border.color: Qt.rgba(0.478, 0.635, 0.969, 0.35)

                Flickable {
                    anchors.fill: parent
                    anchors.margins: 12
                    clip: true
                    contentWidth: width
                    contentHeight: settingsCol.implicitHeight
                    boundsBehavior: Flickable.StopAtBounds

                    ColumnLayout {
                        id: settingsCol
                        width: parent.width
                        spacing: 10

                        Text {
                            Layout.fillWidth: true
                            text: widget.deviceName
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 14
                            font.bold: true
                            color: widget.palette.foreground
                            elide: Text.ElideRight
                        }

                        // ---- drag-to-reposition (edit mode toggled globally from the
                        // taskbar's own button, broadcast via IPC - see setEditMode
                        // below; this just lets you drop back to the auto layout) ----
                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 30
                            visible: widget.customLeft >= 0
                            radius: 8
                            color: resetArea.containsMouse ? widget.argb(widget.palette.color8, 0.5) : widget.argb(widget.palette.color8, 0.3)

                            Text {
                                anchors.centerIn: parent
                                text: widget.isGerman ? "Position zurücksetzen" : "Reset position"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 12
                                color: widget.palette.foreground
                            }

                            MouseArea {
                                id: resetArea
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: widget.resetPosition()
                            }
                        }

                        Text {
                            text: (widget.isGerman ? "Mikrofon" : "Microphone") + ": " + (widget.micMuted ? (widget.isGerman ? "stummgeschaltet" : "muted") : (widget.isGerman ? "aktiv" : "live"))
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 12
                            color: widget.micMuted ? widget.palette.color1 : widget.palette.color2
                        }

                        Text {
                            text: "ChatMix: " + widget.chatmix + " (" + (widget.isGerman ? "Game" : "Game") + " \u2194 Chat)"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 12
                            color: widget.palette.color8
                        }

                        // ---- sidetone (0-128) ----
                        Text {
                            text: (widget.isGerman ? "Sidetone" : "Sidetone") + " (" + widget.sidetone + ")"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 12
                            color: widget.palette.color8
                        }

                        Item {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 20

                            readonly property real shownValue: sidetoneTrack.pressed ? sidetoneDragValue : widget.sidetone / 128
                            property real sidetoneDragValue: 0

                            Rectangle {
                                id: sidetoneSliderTrack
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width
                                height: 6
                                radius: 3
                                color: Qt.rgba(0.478, 0.635, 0.969, 0.15)
                            }
                            Rectangle {
                                anchors.verticalCenter: parent.verticalCenter
                                width: sidetoneSliderTrack.width * Math.max(0, Math.min(1, parent.shownValue))
                                height: 6
                                radius: 3
                                color: widget.palette.accent
                            }
                            Rectangle {
                                anchors.verticalCenter: parent.verticalCenter
                                x: Math.max(0, Math.min(sidetoneSliderTrack.width, sidetoneSliderTrack.width * parent.shownValue)) - width / 2
                                width: 14; height: 14
                                radius: 7
                                color: widget.palette.foreground
                                border.width: sidetoneTrack.pressed ? 2 : 0
                                border.color: widget.palette.accent
                            }

                            MouseArea {
                                id: sidetoneTrack
                                anchors.fill: parent
                                preventStealing: true

                                function valueAt(mx) { return Math.max(0, Math.min(1, mx / width)) }
                                onPressed: (mouse) => { parent.sidetoneDragValue = valueAt(mouse.x) }
                                onPositionChanged: (mouse) => { if (pressed) parent.sidetoneDragValue = valueAt(mouse.x) }
                                onReleased: {
                                    var level = Math.round(parent.sidetoneDragValue * 128)
                                    widget.set(["set-sidetone", level.toString()])
                                }
                            }
                        }

                        // ---- noise filter (off/low/high) ----
                        Text {
                            text: widget.isGerman ? "Rauschfilter" : "Noise filter"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 12
                            color: widget.palette.color8
                        }

                        Flow {
                            Layout.fillWidth: true
                            spacing: 6

                            Repeater {
                                model: [
                                    { value: 0, label: widget.isGerman ? "Aus" : "Off" },
                                    { value: 1, label: widget.isGerman ? "Niedrig" : "Low" },
                                    { value: 2, label: widget.isGerman ? "Hoch" : "High" },
                                ]

                                Rectangle {
                                    required property var modelData
                                    readonly property bool active: modelData.value === widget.noiseFilter
                                    width: nfLabel.implicitWidth + 14
                                    height: 24
                                    radius: 8
                                    color: active ? widget.palette.accent : (nfArea.containsMouse ? widget.argb(widget.palette.color8, 0.35) : "transparent")
                                    border.width: 1
                                    border.color: active ? widget.palette.accent : widget.palette.color8

                                    Text {
                                        id: nfLabel
                                        anchors.centerIn: parent
                                        text: modelData.label
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 11
                                        color: active ? "#0f111a" : widget.palette.foreground
                                    }

                                    MouseArea {
                                        id: nfArea
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            widget.noiseFilter = modelData.value
                                            widget.set(["set-noise-filter", modelData.value.toString()])
                                        }
                                    }
                                }
                            }
                        }

                        // ---- EQ preset (0-9) ----
                        Text {
                            text: widget.isGerman ? "EQ-Preset" : "EQ preset"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 12
                            color: widget.palette.color8
                        }

                        Flow {
                            Layout.fillWidth: true
                            spacing: 6

                            Repeater {
                                model: 10

                                Rectangle {
                                    required property int modelData
                                    readonly property bool active: modelData === widget.eqPreset
                                    width: eqLabel.implicitWidth + 14
                                    height: 24
                                    radius: 8
                                    color: active ? widget.palette.accent : (eqArea.containsMouse ? widget.argb(widget.palette.color8, 0.35) : "transparent")
                                    border.width: 1
                                    border.color: active ? widget.palette.accent : widget.palette.color8

                                    Text {
                                        id: eqLabel
                                        anchors.centerIn: parent
                                        text: modelData
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 11
                                        color: active ? "#0f111a" : widget.palette.foreground
                                    }

                                    MouseArea {
                                        id: eqArea
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            widget.eqPreset = modelData
                                            widget.set(["set-eq-preset", modelData.toString()])
                                        }
                                    }
                                }
                            }
                        }

                        // ---- voice prompts (off/on) ----
                        Text {
                            text: widget.isGerman ? "Sprachansagen" : "Voice prompts"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 12
                            color: widget.palette.color8
                        }

                        Flow {
                            Layout.fillWidth: true
                            spacing: 6

                            Repeater {
                                model: [
                                    { value: 0, label: widget.isGerman ? "Aus" : "Off" },
                                    { value: 1, label: widget.isGerman ? "An" : "On" },
                                ]

                                Rectangle {
                                    required property var modelData
                                    readonly property bool active: modelData.value === widget.voicePrompt
                                    width: vpLabel.implicitWidth + 14
                                    height: 24
                                    radius: 8
                                    color: active ? widget.palette.accent : (vpArea.containsMouse ? widget.argb(widget.palette.color8, 0.35) : "transparent")
                                    border.width: 1
                                    border.color: active ? widget.palette.accent : widget.palette.color8

                                    Text {
                                        id: vpLabel
                                        anchors.centerIn: parent
                                        text: modelData.label
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 11
                                        color: active ? "#0f111a" : widget.palette.foreground
                                    }

                                    MouseArea {
                                        id: vpArea
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            widget.voicePrompt = modelData.value
                                            widget.set(["set-voice-prompt", modelData.value.toString()])
                                        }
                                    }
                                }
                            }
                        }

                        // ---- inactive time (auto-off, 0-90 minutes, 0=never) ----
                        Text {
                            text: (widget.isGerman ? "Auto-Aus nach" : "Auto-off after") + " " + (widget.inactiveTime < 0 ? "?" : widget.inactiveTime) + (widget.isGerman ? " Min" : " min")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 12
                            color: widget.palette.color8
                        }

                        Item {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 20

                            readonly property real shownValue: inactiveTrack.pressed ? inactiveDragValue : Math.max(0, widget.inactiveTime) / 90
                            property real inactiveDragValue: 0

                            Rectangle {
                                id: inactiveSliderTrack
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width
                                height: 6
                                radius: 3
                                color: Qt.rgba(0.478, 0.635, 0.969, 0.15)
                            }
                            Rectangle {
                                anchors.verticalCenter: parent.verticalCenter
                                width: inactiveSliderTrack.width * Math.max(0, Math.min(1, parent.shownValue))
                                height: 6
                                radius: 3
                                color: widget.palette.accent
                            }
                            Rectangle {
                                anchors.verticalCenter: parent.verticalCenter
                                x: Math.max(0, Math.min(inactiveSliderTrack.width, inactiveSliderTrack.width * parent.shownValue)) - width / 2
                                width: 14; height: 14
                                radius: 7
                                color: widget.palette.foreground
                                border.width: inactiveTrack.pressed ? 2 : 0
                                border.color: widget.palette.accent
                            }

                            MouseArea {
                                id: inactiveTrack
                                anchors.fill: parent
                                preventStealing: true

                                function valueAt(mx) { return Math.max(0, Math.min(1, mx / width)) }
                                onPressed: (mouse) => { parent.inactiveDragValue = valueAt(mouse.x) }
                                onPositionChanged: (mouse) => { if (pressed) parent.inactiveDragValue = valueAt(mouse.x) }
                                onReleased: {
                                    var minutes = Math.round(parent.inactiveDragValue * 90)
                                    widget.inactiveTime = minutes
                                    widget.set(["set-inactive-time", minutes.toString()])
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
