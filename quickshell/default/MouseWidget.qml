import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland

// Standalone widget (independent of Bar.qml, same pattern as ThemeWidget.qml), top-left
// corner of the primary screen, right of ThemeWidget's icon row. Click opens Razer mouse
// controls (DPI/poll rate/idle time/low-battery threshold) via openrazer - hidden
// entirely if no Razer device is found, so it's a no-op for anyone without one.
PanelWindow {
    id: widget
    screen: Quickshell.screens.find(function (s) { return s.name === "DP-1" }) || Quickshell.screens[0]
    anchors { top: true; left: true }
    // Stacked below ThemeWidget (own top:10, height 34) instead of next to it: these are
    // independent top-level components with no built-in cross-file layout binding, so a
    // side-by-side left offset would have to guess ThemeWidget's width instead of just
    // its height - which is fixed, so stacking by row is the one that stays aligned
    // regardless of how wide any of these ever get.
    // Overridden entirely once a custom position has been dragged-and-saved (see
    // customLeft/customTop below) - then this fixed corner position is never consulted.
    margins {
        top: widget.effectiveTop
        left: widget.effectiveLeft
    }
    // Exposed so the settings popup below can follow this widget to wherever it
    // actually is (auto layout or dragged) instead of a fixed spot on the screen.
    readonly property int effectiveTop: widget.customTop >= 0 ? widget.customTop : 50
    readonly property int effectiveLeft: widget.customLeft >= 0 ? widget.customLeft : 10
    implicitWidth: visible ? row.implicitWidth + 16 : 0
    implicitHeight: 34
    // Set via IPC (setHidden) while the server dashboard is open, since it's full-width
    // and would otherwise overlap this corner.
    property bool forceHidden: false
    visible: available && !widget.forceHidden
    color: "transparent"
    WlrLayershell.namespace: "mouse-widget"
    WlrLayershell.layer: WlrLayer.Bottom

    readonly property bool isGerman: Qt.locale().name.startsWith("de")
    readonly property string scriptsDir: Quickshell.shellDir + "/scripts"
    readonly property string themeDir: Quickshell.env("HOME") + "/.config/theme"

    property bool settingsOpen: false

    property bool available: false
    property string mouseName: ""
    property int batteryPct: 0
    property bool charging: false
    readonly property bool batteryLow: available && !charging && batteryPct <= 20
    property int dpi: 0
    property int dpiStage: 0
    property var dpiStages: []
    property int pollRate: 0
    property var supportedPollRates: []
    property int idleTime: 0
    // Hardware-capped at 25 regardless of what's asked for - confirmed by testing every
    // value 0-100 against the real device, not documented anywhere.
    property int lowBatteryThreshold: 0

    // Drag-to-reposition: -1 means "no override yet, use the fixed corner position
    // above". editMode is driven by the taskbar's single global edit-mode button (see
    // Bar.qml + setEditMode below), not a per-widget toggle.
    property bool editMode: false
    property int customLeft: -1
    property int customTop: -1
    // Keeps a dragged widget from ever being parked fully off-screen (or straddling an
    // edge after a resolution/monitor change) - both the live drag and a position loaded
    // from disk are clamped into [edgeMargin, screen size - own size - edgeMargin].
    // 10, not some arbitrary smaller gap: the same minimum edge distance every one of
    // these widgets' own fixed corners already uses (ThemeWidget/MouseWidget/RGBWidget/
    // HeadsetWidget's "left: 10" fallback, and ThemeWidget's popups' "left: 10").
    readonly property int edgeMargin: 10
    // Bar.qml's own implicitHeight (hardcoded there too) - Hyprland auto-shifts every
    // other top-anchored layer-shell surface down by the bar's exclusive zone, so a
    // margins.top this widget sets lands on screen at +barHeight, not at its raw value.
    // Confirmed empirically via hyprctl layers (10->44, 50->84 for the fixed corners).
    readonly property int barHeight: 34

    function clampX(x) { return Math.max(widget.edgeMargin, Math.min(widget.screen.width - widget.implicitWidth - widget.edgeMargin, x)) }
    function clampY(y) { return Math.max(widget.edgeMargin, Math.min(widget.screen.height - widget.barHeight - widget.implicitHeight - widget.edgeMargin, y)) }

    function savePosition() {
        posSave.command = ["python3", widget.scriptsDir + "/widget_pos.py", "set", "mouse-widget",
                            Math.round(widget.customLeft).toString(), Math.round(widget.customTop).toString()]
        posSave.running = true
    }

    function resetPosition() {
        widget.customLeft = -1
        widget.customTop = -1
        posClear.running = true
    }

    // Matches Bar.qml's root.palette defaults - kept separate on purpose, these are two
    // independent top-level components (see margins comment above).
    property var palette: ({
        accent: "#1793d1", foreground: "#c0caf5", color1: "#f7768e", color2: "#a6e3a1",
        color8: "#565f89", popup_color: "#1a1b26", widget_color: "#29344c",
    })
    property real popupOpacity: 0.90
    property real widgetOpacity: 0.14

    function argb(hex, alpha) {
        var a = Math.round(Math.max(0, Math.min(1, alpha)) * 255).toString(16).padStart(2, "0")
        return "#" + a + hex.toString().replace("#", "")
    }

    function applyStatus(d) {
        available = !!d.available
        if (!available) return
        mouseName = d.name
        batteryPct = d.pct
        charging = !!d.charging
        dpi = d.dpi
        dpiStage = d.dpi_stage
        dpiStages = d.dpi_stages
        pollRate = d.poll_rate
        supportedPollRates = d.supported_poll_rates
        idleTime = d.idle_time
        lowBatteryThreshold = d.low_battery_threshold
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
        command: ["python3", widget.scriptsDir + "/mouse.py", "status"]
        stdout: StdioCollector { id: statusCollector }
        onExited: {
            try { widget.applyStatus(JSON.parse(statusCollector.text)) }
            catch (e) { widget.available = false }
        }
    }

    // Re-run statusProc, then apply the fresh state - shared by every set-* control in
    // the popup, so each one's write is followed by a real read instead of just
    // assuming it took.
    Process {
        id: setProc
        stdout: StdioCollector { id: setCollector }
        onExited: {
            try { widget.applyStatus(JSON.parse(setCollector.text)) }
            catch (e) {}
        }
    }

    function set(args) {
        setProc.command = ["python3", widget.scriptsDir + "/mouse.py"].concat(args)
        setProc.running = true
    }

    // 60s, not 1s: querying openrazer's daemon over D-Bus is much heavier than reading
    // /proc, and a mouse's battery doesn't change fast enough to need more than that.
    Timer { interval: 300; running: true; repeat: false; onTriggered: { widget.refreshPalette(); statusProc.running = true } }
    Timer { interval: 60000; running: true; repeat: true; onTriggered: statusProc.running = true }

    function loadPosition() { posLoad.running = true }

    Process {
        id: posLoad
        command: ["python3", widget.scriptsDir + "/widget_pos.py", "get"]
        stdout: StdioCollector { id: posLoadCollector }
        onExited: {
            // Reset first, then apply - so switching to a profile that doesn't mention
            // this widget correctly drops it back to the auto layout instead of leaving
            // whatever was set before the switch.
            widget.customLeft = -1
            widget.customTop = -1
            try {
                var p = JSON.parse(posLoadCollector.text)["mouse-widget"]
                if (p) { widget.customLeft = widget.clampX(p.left); widget.customTop = widget.clampY(p.top) }
            } catch (e) {}
        }
    }
    Timer { interval: 100; running: true; repeat: false; onTriggered: widget.loadPosition() }

    // Re-clamp a dragged position if the screen itself changes size (resolution switch,
    // monitor swap) - a profile saved on one layout should never end up unreachable on
    // another.
    Connections {
        target: widget.screen
        function onWidthChanged() { if (widget.customLeft >= 0) widget.customLeft = widget.clampX(widget.customLeft) }
        function onHeightChanged() { if (widget.customTop >= 0) widget.customTop = widget.clampY(widget.customTop) }
    }

    Process { id: posSave }
    Process {
        id: posClear
        command: ["python3", widget.scriptsDir + "/widget_pos.py", "clear", "mouse-widget"]
    }

    // Without this, a color/opacity change in ThemeWidget's editor only reaches this
    // widget the next time it happens to run refreshPalette() itself (e.g. opening its
    // own settings popup) - render.py's reload_apps() broadcasts "changed" here too now.
    IpcHandler {
        target: "mouse-widget"

        function changed(): void {
            widget.refreshPalette()
        }

        function setEditMode(on: string): void {
            widget.editMode = (on === "1")
        }

        // Broadcast by widget_pos_presets.py after switching the active layout profile.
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
        // Same resting look as ThemeWidget's own icon row (subtle fill + border, not
        // just transparent-until-hover) - all these corner widgets should read as one
        // family at a glance, not as one themed button next to one plain-looking one.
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
                text: "󰍽"
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 14
                color: (mouseArea.containsMouse || widget.settingsOpen) ? "#0f111a" : (widget.batteryLow ? widget.palette.color1 : widget.palette.color2)
            }
            Text {
                text: widget.batteryPct + "%" + (widget.charging ? "" : "")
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
                if (widget.customLeft < 0) widget.customLeft = 10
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
                if (widget.settingsOpen) widget.refreshPalette()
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
            implicitWidth: 280
            implicitHeight: settingsCol.implicitHeight + 24
            color: "transparent"
            WlrLayershell.namespace: "mouse-widget-settings"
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

                ColumnLayout {
                    id: settingsCol
                    anchors.fill: parent
                    anchors.margins: 12
                    spacing: 10

                    Text {
                        Layout.fillWidth: true
                        text: widget.mouseName
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 14
                        font.bold: true
                        color: widget.palette.foreground
                        elide: Text.ElideRight
                    }

                    // ---- drag-to-reposition (edit mode toggled globally from the
                    // taskbar's own button - see Bar.qml) ----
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

                    // ---- DPI stages ----
                    Text {
                        text: "DPI (" + widget.dpi + ")"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                        color: widget.palette.color8
                    }

                    Flow {
                        Layout.fillWidth: true
                        spacing: 6

                        Repeater {
                            model: widget.dpiStages

                            Rectangle {
                                required property var modelData
                                required property int index
                                readonly property bool active: index === widget.dpiStage
                                width: dpiLabel.implicitWidth + 14
                                height: 24
                                radius: 8
                                color: active ? widget.palette.accent : (dpiArea.containsMouse ? widget.argb(widget.palette.color8, 0.35) : "transparent")
                                border.width: 1
                                border.color: active ? widget.palette.accent : widget.palette.color8

                                Text {
                                    id: dpiLabel
                                    anchors.centerIn: parent
                                    text: modelData
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 11
                                    color: active ? "#0f111a" : widget.palette.foreground
                                }

                                MouseArea {
                                    id: dpiArea
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: widget.set(["set-dpi-stage", index.toString()])
                                }
                            }
                        }
                    }

                    // ---- poll rate ----
                    Text {
                        text: (widget.isGerman ? "Abfragerate" : "Poll rate") + " (" + widget.pollRate + " Hz)"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                        color: widget.palette.color8
                    }

                    Flow {
                        Layout.fillWidth: true
                        spacing: 6

                        Repeater {
                            model: widget.supportedPollRates

                            Rectangle {
                                required property var modelData
                                readonly property bool active: modelData === widget.pollRate
                                width: pollLabel.implicitWidth + 14
                                height: 24
                                radius: 8
                                color: active ? widget.palette.accent : (pollArea.containsMouse ? widget.argb(widget.palette.color8, 0.35) : "transparent")
                                border.width: 1
                                border.color: active ? widget.palette.accent : widget.palette.color8

                                Text {
                                    id: pollLabel
                                    anchors.centerIn: parent
                                    text: modelData
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 11
                                    color: active ? "#0f111a" : widget.palette.foreground
                                }

                                MouseArea {
                                    id: pollArea
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: widget.set(["set-poll-rate", modelData.toString()])
                                }
                            }
                        }
                    }

                    // ---- idle time (wireless sleep timeout, 60-900s) ----
                    Text {
                        text: (widget.isGerman ? "Ruhezustand nach" : "Sleep after") + " " + widget.idleTime + "s"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                        color: widget.palette.color8
                    }

                    Item {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 20

                        readonly property real shownValue: idleTrack.pressed ? idleDragValue : (widget.idleTime - 60) / (900 - 60)
                        property real idleDragValue: 0

                        Rectangle {
                            id: idleSliderTrack
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width
                            height: 6
                            radius: 3
                            color: Qt.rgba(0.478, 0.635, 0.969, 0.15)
                        }
                        Rectangle {
                            anchors.verticalCenter: parent.verticalCenter
                            width: idleSliderTrack.width * Math.max(0, Math.min(1, parent.shownValue))
                            height: 6
                            radius: 3
                            color: widget.palette.accent
                        }
                        Rectangle {
                            anchors.verticalCenter: parent.verticalCenter
                            x: Math.max(0, Math.min(idleSliderTrack.width, idleSliderTrack.width * parent.shownValue)) - width / 2
                            width: 14; height: 14
                            radius: 7
                            color: widget.palette.foreground
                            border.width: idleTrack.pressed ? 2 : 0
                            border.color: widget.palette.accent
                        }

                        MouseArea {
                            id: idleTrack
                            anchors.fill: parent
                            preventStealing: true

                            function valueAt(mx) { return Math.max(0, Math.min(1, mx / width)) }
                            onPressed: (mouse) => { parent.idleDragValue = valueAt(mouse.x) }
                            onPositionChanged: (mouse) => { if (pressed) parent.idleDragValue = valueAt(mouse.x) }
                            onReleased: {
                                var seconds = Math.round(60 + parent.idleDragValue * (900 - 60))
                                widget.set(["set-idle-time", seconds.toString()])
                            }
                        }
                    }

                    // ---- low battery threshold (hardware-capped at 25%) ----
                    Text {
                        text: (widget.isGerman ? "Akku-Warnung bei" : "Low battery warning at") + " " + widget.lowBatteryThreshold + "%"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                        color: widget.palette.color8
                    }

                    Item {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 20

                        readonly property real shownValue: battTrack.pressed ? battDragValue : widget.lowBatteryThreshold / 25
                        property real battDragValue: 0

                        Rectangle {
                            id: battSliderTrack
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width
                            height: 6
                            radius: 3
                            color: Qt.rgba(0.478, 0.635, 0.969, 0.15)
                        }
                        Rectangle {
                            anchors.verticalCenter: parent.verticalCenter
                            width: battSliderTrack.width * Math.max(0, Math.min(1, parent.shownValue))
                            height: 6
                            radius: 3
                            color: widget.palette.accent
                        }
                        Rectangle {
                            anchors.verticalCenter: parent.verticalCenter
                            x: Math.max(0, Math.min(battSliderTrack.width, battSliderTrack.width * parent.shownValue)) - width / 2
                            width: 14; height: 14
                            radius: 7
                            color: widget.palette.foreground
                            border.width: battTrack.pressed ? 2 : 0
                            border.color: widget.palette.accent
                        }

                        MouseArea {
                            id: battTrack
                            anchors.fill: parent
                            preventStealing: true

                            function valueAt(mx) { return Math.max(0, Math.min(1, mx / width)) }
                            onPressed: (mouse) => { parent.battDragValue = valueAt(mouse.x) }
                            onPositionChanged: (mouse) => { if (pressed) parent.battDragValue = valueAt(mouse.x) }
                            onReleased: {
                                var pct = Math.round(parent.battDragValue * 25)
                                widget.set(["set-low-battery-threshold", pct.toString()])
                            }
                        }
                    }
                }
            }
        }
    }
}
