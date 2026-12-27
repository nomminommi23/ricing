import QtQuick
import QtQuick.Layouts
import QtQuick.Shapes
import Quickshell
import Quickshell.Io
import Quickshell.Wayland

// Full "cluster drawer" overlay for the two servers tracked in Bar.qml's server-stats
// mode - opened by clicking the hostname+ping pill there. Everything in the compact bar
// pills is read-only and already fetched by Bar.qml at a slow 60s cadence; this window
// reuses that same state (targetBar.server*) for CPU/RAM/disk/load, and only adds its OWN
// faster-polling state for the things that only make sense while someone is actively
// watching this screen: a live network sparkline (sampled every ~2.5s, so it needs its
// own single-shot byte counter script rather than server_stats.sh's already-rate-limited
// snapshot), a service/container list, and a journalctl tail - all three stop entirely
// the moment this window is closed (it's just a destroyed PanelWindow, no manual
// cleanup needed), so none of it runs in the background unwatched.
PanelWindow {
    id: dash
    required property var targetBar

    screen: targetBar.modelData
    anchors { top: true; bottom: true; left: true; right: true }
    // Full width, flush with the bar's bottom edge (zero gap). margins.top is 0, not
    // barHeight: the bar's own exclusive zone already pushes every other top-anchored
    // layer-shell surface down by barHeight before margins are applied (confirmed via
    // hyprctl layers - the floating corner widgets sit at y=44/84, i.e. barHeight+10/+50,
    // not 10/50 - so adding barHeight again here would double it, landing at 2*barHeight
    // instead of flush). The panel itself is a narrower, centered "drawer" inset from the
    // window's edges via sideMargin below, connected to the bar above via an inverse
    // (concave) fillet instead of a plain window margin. See the Shape further down for
    // the actual curve.
    margins { top: 0; bottom: 24; left: 0; right: 0 }
    color: "transparent"
    WlrLayershell.namespace: "server-dashboard"
    WlrLayershell.layer: WlrLayer.Top

    readonly property bool isGerman: Qt.locale().name.startsWith("de")
    readonly property string scriptsDir: Quickshell.shellDir + "/scripts"
    readonly property string themeDir: Quickshell.env("HOME") + "/.config/theme"
    readonly property int barHeight: 34
    // Shared with Bar.qml (its own bottom accent line needs the exact same side margin
    // and fillet radius so the two curves/colors line up) - read from there instead of
    // duplicating the numbers here.
    readonly property int sideMargin: targetBar.dashboardSideMargin
    readonly property real topFilletRadius: targetBar.dashboardTopFilletRadius
    readonly property int bottomCornerRadius: 16
    // This curve starts in this window's very first screen row, right below the row the
    // bar's own line ends in - two different layer-shell surfaces, so they can never
    // share a row and always show a 1px vertical step at 1:1 even though they're
    // mathematically tangent. Bar.qml's line now runs a few px further across that seam
    // (dashboardSeamOverlapPx) instead, so trim this curve's near-flat start/end by the
    // matching angle - the overlap is covered by that one crisp line, not by two.
    readonly property real touchGapRad: Math.asin(Math.min(1, targetBar.dashboardSeamOverlapPx / dash.topFilletRadius))
    readonly property real touchGapDeg: touchGapRad * 180 / Math.PI

    // Matches Bar.qml's root.palette defaults - kept separate on purpose, same reason as
    // every other standalone widget in this rice (HeadsetWidget.qml etc.).
    property var palette: ({
        accent: "#1793d1", foreground: "#c0caf5",
        color1: "#f7768e", color2: "#a6e3a1", color3: "#f9e2af",
        color5: "#cba6f7", color6: "#89dceb", color8: "#565f89", color12: "#7aa2f7",
        bar_color: "#12131b", pill_color: "#1a1b26", popup_color: "#1a1b26",
    })
    property real popupOpacity: 0.90

    function argb(hex, alpha) {
        var a = Math.round(Math.max(0, Math.min(1, alpha)) * 255).toString(16).padStart(2, "0")
        return "#" + a + hex.toString().replace("#", "")
    }

    function refreshPalette() { paletteDump.running = true }

    Process {
        id: paletteDump
        command: ["python3", dash.themeDir + "/render.py", "--dump"]
        stdout: StdioCollector { id: paletteDumpCollector }
        onExited: {
            try {
                var c = JSON.parse(paletteDumpCollector.text)
                if ("popup_opacity" in c) dash.popupOpacity = c.popup_opacity
                var p = {}
                for (var key in dash.palette) p[key] = (key in c) ? c[key] : dash.palette[key]
                dash.palette = p
            } catch (e) {}
        }
    }

    IpcHandler {
        target: "server-dashboard"
        function changed(): void { dash.refreshPalette() }
    }

    // No HyprlandFocusGrab here on purpose: grabbing keyboard focus made Hyprland draw
    // its own 2px active-border (col.active_border, normal convex rounding) around the
    // whole window, on top of this panel's own border - closing only via the X button
    // or re-clicking the pill instead avoids that entirely.

    // ---- dashboard-only data: services/logs/live network, all fetched only while
    // this window exists ----
    readonly property string currentHost: targetBar.serverHosts[targetBar.statsMode] || ""

    property string servicesKind: "none"
    property var servicesList: []
    property string logsText: ""

    property int pendingUpdates: 0
    property int pendingSecurityUpdates: 0
    property bool updateRunning: false
    property string updateOutput: ""

    property var netHistory: []
    property real netPrevRx: -1
    property real netPrevTx: -1
    property real netPrevT: 0
    property real netRxKBps: 0
    property real netTxKBps: 0
    readonly property real netHistoryMax: {
        var m = 1
        for (var i = 0; i < dash.netHistory.length; i++) {
            m = Math.max(m, dash.netHistory[i].rx, dash.netHistory[i].tx)
        }
        return m
    }

    function refreshAll() {
        servicesProc.running = true
        logsProc.running = true
        netNowProc.running = true
        updatesCheckProc.running = true
    }

    Process {
        id: updatesCheckProc
        command: ["bash", dash.scriptsDir + "/server_updates_check.sh", dash.currentHost]
        stdout: StdioCollector { id: updatesCheckCollector }
        onExited: {
            var p = updatesCheckCollector.text.trim().split("|")
            dash.pendingUpdates = parseInt(p[0]) || 0
            dash.pendingSecurityUpdates = parseInt(p[1]) || 0
        }
    }

    // Streams apt's output line-by-line as it runs (SplitParser, not StdioCollector -
    // this can take minutes and the dashboard shows it live rather than only at exit).
    Process {
        id: updateProc
        command: ["bash", dash.scriptsDir + "/server_update.sh", dash.currentHost]
        stdout: SplitParser {
            onRead: data => {
                dash.updateOutput += data + "\n"
                if (data.indexOf("DASHBOARD_UPDATE_DONE_EXIT=") !== -1) {
                    dash.updateRunning = false
                    updatesCheckProc.running = true
                }
            }
        }
        onExited: dash.updateRunning = false
    }

    function startUpdate() {
        dash.updateOutput = ""
        dash.updateRunning = true
        updateProc.running = true
    }

    Process {
        id: servicesProc
        command: ["bash", dash.scriptsDir + "/server_services.sh", dash.currentHost]
        stdout: StdioCollector { id: servicesCollector }
        onExited: {
            var t = servicesCollector.text.trim()
            var sep = t.indexOf("|")
            if (sep < 0) { dash.servicesKind = "none"; dash.servicesList = []; return }
            dash.servicesKind = t.substring(0, sep)
            var rest = t.substring(sep + 1)
            dash.servicesList = rest === "" ? [] : rest.split(";").filter(function (s) { return s !== "" }).map(function (s) {
                var f = s.split(",")
                return { name: f[0] || "", status: f[1] || "" }
            })
        }
    }

    Process {
        id: logsProc
        command: ["bash", dash.scriptsDir + "/server_logs.sh", dash.currentHost, "40"]
        stdout: StdioCollector { id: logsCollector }
        onExited: dash.logsText = logsCollector.text
    }

    Process {
        id: netNowProc
        command: ["bash", dash.scriptsDir + "/server_net_now.sh", dash.currentHost]
        stdout: StdioCollector { id: netNowCollector }
        onExited: {
            var p = netNowCollector.text.trim().split("|")
            if (p.length < 3) return
            var rx = parseFloat(p[1]) || 0
            var tx = parseFloat(p[2]) || 0
            var now = Date.now()
            if (dash.netPrevT > 0) {
                var dt = (now - dash.netPrevT) / 1000
                if (dt > 0) {
                    dash.netRxKBps = Math.max(0, rx - dash.netPrevRx) / 1024 / dt
                    dash.netTxKBps = Math.max(0, tx - dash.netPrevTx) / 1024 / dt
                    var h = dash.netHistory.slice()
                    h.push({ rx: dash.netRxKBps, tx: dash.netTxKBps })
                    if (h.length > 24) h.shift()
                    dash.netHistory = h
                }
            }
            dash.netPrevT = now
            dash.netPrevRx = rx
            dash.netPrevTx = tx
        }
    }

    // Fast only here, only while open - Bar.qml's own ambient server pills stay on
    // their 60s cadence, see its property block's comment for why.
    Timer { interval: 2500; running: true; repeat: true; onTriggered: netNowProc.running = true }
    Timer { interval: 15000; running: true; repeat: true; onTriggered: { servicesProc.running = true; logsProc.running = true } }
    Timer { interval: 1000; running: true; repeat: true; onTriggered: clockText.text = Qt.formatDateTime(new Date(), "dd.MM. hh:mm:ss") }

    Connections {
        target: targetBar
        function onStatsModeChanged() {
            dash.netHistory = []
            dash.netPrevT = 0
            dash.netPrevRx = -1
            dash.netPrevTx = -1
            dash.refreshAll()
        }
    }

    Component.onCompleted: {
        dash.refreshPalette()
        dash.refreshAll()
    }

    function fmtRate(kbps) {
        if (kbps >= 1024) return (kbps / 1024).toFixed(1) + " MB/s"
        return Math.round(kbps) + " KB/s"
    }

    function statusColor(status) {
        if (status === "up" || status === "active") return dash.palette.color2
        if (status === "failed") return dash.palette.color1
        return dash.palette.color8
    }

    // Centered "drawer" inset from the full-width window by sideMargin on each side -
    // connects to the bar above via an inverse (concave) fillet at the top corners
    // (topFilletRadius) and normal convex corners at the bottom (bottomCornerRadius).
    Item {
        id: panelArea
        x: dash.sideMargin
        y: 0
        width: parent.width - 2 * dash.sideMargin
        height: parent.height

        Shape {
            anchors.fill: parent
            preferredRendererType: Shape.CurveRenderer

            // Fill: fully closed outline (including the top edge), no visible stroke.
            ShapePath {
                fillColor: dash.argb(dash.palette.bar_color, dash.popupOpacity)
                strokeColor: "transparent"
                startX: 0
                startY: 0
                PathArc { x: dash.topFilletRadius; y: dash.topFilletRadius; radiusX: dash.topFilletRadius; radiusY: dash.topFilletRadius; direction: PathArc.Clockwise }
                PathLine { x: dash.topFilletRadius; y: panelArea.height - dash.bottomCornerRadius }
                PathArc { x: dash.topFilletRadius + dash.bottomCornerRadius; y: panelArea.height; radiusX: dash.bottomCornerRadius; radiusY: dash.bottomCornerRadius; direction: PathArc.Counterclockwise }
                PathLine { x: panelArea.width - dash.topFilletRadius - dash.bottomCornerRadius; y: panelArea.height }
                PathArc { x: panelArea.width - dash.topFilletRadius; y: panelArea.height - dash.bottomCornerRadius; radiusX: dash.bottomCornerRadius; radiusY: dash.bottomCornerRadius; direction: PathArc.Counterclockwise }
                PathLine { x: panelArea.width - dash.topFilletRadius; y: dash.topFilletRadius }
                PathArc { x: panelArea.width; y: 0; radiusX: dash.topFilletRadius; radiusY: dash.topFilletRadius; direction: PathArc.Clockwise }
                PathLine { x: 0; y: 0 }
            }

            // Stroke: same outline, same blue as the bar's own bottom line (root.argb
            // (accent, 0.45) there), minus the top edge (no seam against the bar). The
            // two top corners are trimmed back by touchGapDeg - see its comment above.
            ShapePath {
                fillColor: "transparent"
                strokeColor: dash.argb(dash.palette.accent, 0.45)
                strokeWidth: 1
                startX: dash.topFilletRadius * Math.sin(dash.touchGapRad)
                startY: dash.topFilletRadius * (1 - Math.cos(dash.touchGapRad))
                PathAngleArc {
                    centerX: 0; centerY: dash.topFilletRadius
                    radiusX: dash.topFilletRadius; radiusY: dash.topFilletRadius
                    startAngle: 270 + dash.touchGapDeg
                    sweepAngle: 90 - dash.touchGapDeg
                }
                PathLine { x: dash.topFilletRadius; y: panelArea.height - dash.bottomCornerRadius }
                PathArc { x: dash.topFilletRadius + dash.bottomCornerRadius; y: panelArea.height; radiusX: dash.bottomCornerRadius; radiusY: dash.bottomCornerRadius; direction: PathArc.Counterclockwise }
                PathLine { x: panelArea.width - dash.topFilletRadius - dash.bottomCornerRadius; y: panelArea.height }
                PathArc { x: panelArea.width - dash.topFilletRadius; y: panelArea.height - dash.bottomCornerRadius; radiusX: dash.bottomCornerRadius; radiusY: dash.bottomCornerRadius; direction: PathArc.Counterclockwise }
                PathLine { x: panelArea.width - dash.topFilletRadius; y: dash.topFilletRadius }
            }
            ShapePath {
                fillColor: "transparent"
                strokeColor: dash.argb(dash.palette.accent, 0.45)
                strokeWidth: 1
                startX: panelArea.width - dash.topFilletRadius
                startY: dash.topFilletRadius
                PathAngleArc {
                    centerX: panelArea.width; centerY: dash.topFilletRadius
                    radiusX: dash.topFilletRadius; radiusY: dash.topFilletRadius
                    startAngle: 180
                    sweepAngle: 90 - dash.touchGapDeg
                }
            }
        }

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 20
            // The top concave fillet eats further into the corner than a flat 20px
            // margin clears (at y:20 the fill only starts at x~30, clipping the header
            // icon) - push the header below topFilletRadius entirely so no x position
            // can be cut off, instead of chasing the curve's math per-element.
            anchors.topMargin: dash.topFilletRadius + 4
            // The panel's own straight sides aren't at x:0/width - the top fillet pulls
            // them in to topFilletRadius from each edge (and the bottom corner pulls
            // them in further still, to topFilletRadius+bottomCornerRadius, right at the
            // very bottom row) - a flat 20px margin is narrower than that inset, so
            // right-aligned content (the footer's status text) hung off the real edge
            // into the transparent area outside the panel. Match the deepest inset.
            anchors.leftMargin: dash.topFilletRadius + dash.bottomCornerRadius
            anchors.rightMargin: dash.topFilletRadius + dash.bottomCornerRadius
            spacing: 14

            // ---- header ----
            RowLayout {
                Layout.fillWidth: true
                spacing: 10

                Text {
                    text: "\uf233"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 18
                    color: dash.palette.accent
                }
                Text {
                    text: dash.isGerman ? "SERVER-DASHBOARD" : "SERVER DASHBOARD"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 16
                    font.bold: true
                    color: dash.palette.foreground
                }
                Item { Layout.fillWidth: true }
                Text {
                    id: clockText
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 12
                    color: dash.palette.color8
                }
                Rectangle {
                    id: closeBtn
                    width: 26
                    height: 26
                    radius: 8
                    color: closeArea.containsMouse ? dash.palette.accent : dash.argb(dash.palette.pill_color, dash.popupOpacity)
                    Text {
                        anchors.centerIn: parent
                        text: "\uf00d"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                        color: closeArea.containsMouse ? "#0f111a" : dash.palette.color12
                    }
                    MouseArea {
                        id: closeArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: targetBar.serverDashboardOpen = false
                    }
                }
            }

            // ---- body: 3 columns ----
            RowLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 16

                // ===== LEFT: nodes + CPU/RAM =====
                ColumnLayout {
                    Layout.preferredWidth: 300
                    Layout.fillHeight: true
                    spacing: 10

                    Text {
                        text: dash.isGerman ? "SERVER-KNOTEN" : "SERVER NODES"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                        font.bold: true
                        color: dash.palette.color8
                    }

                    Repeater {
                        model: [1, 2]
                        delegate: Rectangle {
                            id: nodeRow
                            required property int modelData
                            readonly property bool active: targetBar.statsMode === modelData
                            Layout.fillWidth: true
                            Layout.preferredHeight: 38
                            radius: 8
                            color: active ? dash.argb(dash.palette.accent, 0.22) : dash.argb(dash.palette.pill_color, dash.popupOpacity)
                            border.width: active ? 1 : 0
                            border.color: dash.palette.accent

                            RowLayout {
                                anchors.fill: parent
                                anchors.margins: 10
                                spacing: 8
                                Rectangle {
                                    width: 8
                                    height: 8
                                    radius: 4
                                    color: nodeRow.active ? (targetBar.serverAvailable ? dash.palette.color2 : dash.palette.color1) : dash.palette.color8
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: targetBar.serverShortNames[nodeRow.modelData]
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 13
                                    color: dash.palette.foreground
                                    elide: Text.ElideRight
                                }
                            }
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: targetBar.statsMode = nodeRow.modelData
                            }
                        }
                    }

                    // Quick pill row - same values as the bar's own pills, kept here too
                    // so the dashboard works as an at-a-glance view on its own.
                    Flow {
                        Layout.fillWidth: true
                        spacing: 6

                        Rectangle {
                            width: pingPillRow.implicitWidth + 14
                            height: 24
                            radius: 8
                            color: dash.argb(dash.palette.pill_color, dash.popupOpacity)
                            Row {
                                id: pingPillRow
                                anchors.centerIn: parent
                                spacing: 5
                                Text { text: "\uf362"; font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 11; color: dash.palette.color6 }
                                Text {
                                    text: targetBar.serverPingMs >= 0 ? (Math.round(targetBar.serverPingMs) + " ms") : "–"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 11
                                    color: dash.palette.foreground
                                }
                            }
                        }
                        Rectangle {
                            width: diskPillRow.implicitWidth + 14
                            height: 24
                            radius: 8
                            color: dash.argb(dash.palette.pill_color, dash.popupOpacity)
                            Row {
                                id: diskPillRow
                                anchors.centerIn: parent
                                spacing: 5
                                Text { text: "\uf0a0"; font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 11; color: dash.palette.color3 }
                                Text {
                                    text: targetBar.serverAvailable ? (targetBar.serverCurrentDisk.pct + "%") : "–"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 11
                                    color: dash.palette.foreground
                                }
                            }
                        }
                        Rectangle {
                            width: netPillRow.implicitWidth + 14
                            height: 24
                            radius: 8
                            color: dash.argb(dash.palette.pill_color, dash.popupOpacity)
                            Row {
                                id: netPillRow
                                anchors.centerIn: parent
                                spacing: 5
                                Text { text: "\u{f0200}"; font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 11; color: dash.palette.color5 }
                                Text {
                                    text: "↓" + dash.fmtRate(dash.netRxKBps) + " ↑" + dash.fmtRate(dash.netTxKBps)
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 11
                                    color: dash.palette.foreground
                                }
                            }
                        }
                    }

                    // CPU ring
                    Item {
                        id: cpuRing
                        Layout.fillWidth: true
                        Layout.preferredHeight: 150
                        Canvas {
                            id: cpuCanvas
                            anchors.fill: parent
                            readonly property real pct: targetBar.serverAvailable ? targetBar.serverCpuPct : 0
                            onPctChanged: requestPaint()
                            onPaint: {
                                var ctx = getContext("2d")
                                ctx.reset()
                                var cx = width / 2, cy = height / 2, r = Math.min(width, height) / 2 - 12
                                ctx.lineWidth = 10
                                ctx.strokeStyle = dash.palette.color8
                                ctx.beginPath()
                                ctx.arc(cx, cy, r, 0, Math.PI * 2)
                                ctx.stroke()
                                ctx.lineCap = "round"
                                ctx.strokeStyle = dash.palette.color12
                                ctx.beginPath()
                                ctx.arc(cx, cy, r, -Math.PI / 2, -Math.PI / 2 + (pct / 100) * Math.PI * 2)
                                ctx.stroke()
                            }
                        }
                        Column {
                            anchors.centerIn: parent
                            spacing: 2
                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: (targetBar.serverAvailable ? targetBar.serverCpuPct : "--") + "%"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 22
                                font.bold: true
                                color: dash.palette.foreground
                            }
                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: "CPU"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                color: dash.palette.color8
                            }
                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                // Constrained to the drawn circle's own diameter, not the
                                // Item's full (fillWidth) box - otherwise long load values
                                // spill out sideways past the ring's stroke itself.
                                width: Math.min(cpuRing.width, cpuRing.height) - 40
                                horizontalAlignment: Text.AlignHCenter
                                wrapMode: Text.WordWrap
                                text: targetBar.serverAvailable ? (targetBar.serverPerCore.length + (dash.isGerman ? " Kerne · Last " : " cores · load ") + targetBar.serverLoad1 + "/" + targetBar.serverLoad5 + "/" + targetBar.serverLoad15) : "–"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 9
                                color: dash.palette.color8
                            }
                        }
                    }

                    // RAM ring
                    Item {
                        id: ramRing
                        Layout.fillWidth: true
                        Layout.preferredHeight: 150
                        Canvas {
                            id: ramCanvas
                            anchors.fill: parent
                            readonly property real pct: targetBar.serverAvailable ? targetBar.serverMemPct : 0
                            onPctChanged: requestPaint()
                            onPaint: {
                                var ctx = getContext("2d")
                                ctx.reset()
                                var cx = width / 2, cy = height / 2, r = Math.min(width, height) / 2 - 12
                                ctx.lineWidth = 10
                                ctx.strokeStyle = dash.palette.color8
                                ctx.beginPath()
                                ctx.arc(cx, cy, r, 0, Math.PI * 2)
                                ctx.stroke()
                                ctx.lineCap = "round"
                                ctx.strokeStyle = dash.palette.color5
                                ctx.beginPath()
                                ctx.arc(cx, cy, r, -Math.PI / 2, -Math.PI / 2 + (pct / 100) * Math.PI * 2)
                                ctx.stroke()
                            }
                        }
                        Column {
                            anchors.centerIn: parent
                            spacing: 2
                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: (targetBar.serverAvailable ? targetBar.serverMemPct : "--") + "%"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 22
                                font.bold: true
                                color: dash.palette.foreground
                            }
                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: "RAM"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                color: dash.palette.color8
                            }
                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                width: Math.min(ramRing.width, ramRing.height) - 40
                                horizontalAlignment: Text.AlignHCenter
                                wrapMode: Text.WordWrap
                                text: targetBar.serverAvailable ? (targetBar.serverMemUsed.toFixed(1) + " / " + targetBar.serverMemTotal.toFixed(1) + " GB") : "–"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 9
                                color: dash.palette.color8
                            }
                        }
                    }

                    Text {
                        text: dash.isGerman ? "AKTIONEN" : "ACTIONS"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                        font.bold: true
                        color: dash.palette.color8
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: actionsCol.implicitHeight + 16
                        radius: 10
                        color: dash.argb(dash.palette.bar_color, 0.85)
                        border.width: 1
                        border.color: dash.palette.color8

                        ColumnLayout {
                            id: actionsCol
                            anchors.fill: parent
                            anchors.margins: 8
                            spacing: 8

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8

                                Text {
                                    Layout.fillWidth: true
                                    wrapMode: Text.WordWrap
                                    text: dash.pendingUpdates > 0
                                        ? (dash.pendingUpdates + (dash.isGerman ? " Updates verfügbar" : " updates available")
                                            + (dash.pendingSecurityUpdates > 0
                                                ? (" (" + dash.pendingSecurityUpdates + (dash.isGerman ? " sicherheitsrelevant)" : " security)"))
                                                : ""))
                                        : (dash.isGerman ? "System aktuell" : "System up to date")
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 11
                                    color: dash.pendingSecurityUpdates > 0 ? dash.palette.color1 : dash.palette.color8
                                }

                                Rectangle {
                                    width: updateBtnText.implicitWidth + 16
                                    height: 24
                                    radius: 6
                                    color: updateBtnArea.containsMouse ? dash.palette.accent : dash.argb(dash.palette.pill_color, dash.popupOpacity)
                                    Text {
                                        id: updateBtnText
                                        anchors.centerIn: parent
                                        text: dash.updateRunning ? (dash.isGerman ? "läuft…" : "running…") : "Update"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 10
                                        color: updateBtnArea.containsMouse ? "#0f111a" : dash.palette.foreground
                                    }
                                    MouseArea {
                                        id: updateBtnArea
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        enabled: !dash.updateRunning
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: dash.startUpdate()
                                    }
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 120
                                visible: dash.updateRunning || dash.updateOutput !== ""
                                radius: 8
                                color: dash.argb(dash.palette.bar_color, 0.6)
                                border.width: 1
                                border.color: dash.palette.color8
                                clip: true

                                Flickable {
                                    id: updateFlick
                                    anchors.fill: parent
                                    anchors.margins: 6
                                    contentWidth: width
                                    contentHeight: updateOutText.implicitHeight
                                    clip: true
                                    boundsBehavior: Flickable.StopAtBounds
                                    onContentHeightChanged: updateFlick.contentY = Math.max(0, updateFlick.contentHeight - updateFlick.height)

                                    Text {
                                        id: updateOutText
                                        width: updateFlick.width
                                        text: dash.updateOutput
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        color: dash.palette.color8
                                        wrapMode: Text.Wrap
                                    }
                                }
                            }

                        }
                    }

                    Item { Layout.fillHeight: true }
                }

                // ===== MIDDLE: telemetry + storage =====
                ColumnLayout {
                    Layout.preferredWidth: 400
                    Layout.fillHeight: true
                    spacing: 10

                    Text {
                        text: dash.isGerman ? "TELEMETRIE & SPEICHER" : "TELEMETRY & STORAGE"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                        font.bold: true
                        color: dash.palette.color8
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 170
                        radius: 10
                        color: dash.argb(dash.palette.bar_color, 0.85)
                        border.width: 1
                        border.color: dash.palette.color8

                        ColumnLayout {
                            anchors.fill: parent
                            anchors.margins: 10
                            spacing: 6

                            Text {
                                text: (dash.isGerman ? "Netzwerk · 60s-Verlauf · " : "Network · 60s history · ") +
                                      "↓" + dash.fmtRate(dash.netRxKBps) + " ↑" + dash.fmtRate(dash.netTxKBps)
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 10
                                color: dash.palette.color8
                            }

                            Item {
                                Layout.fillWidth: true
                                Layout.fillHeight: true

                                Row {
                                    anchors.bottom: parent.bottom
                                    anchors.right: parent.right
                                    height: parent.height
                                    spacing: 2
                                    Repeater {
                                        model: dash.netHistory
                                        delegate: Item {
                                            required property var modelData
                                            width: 10
                                            height: parent.height
                                            Rectangle {
                                                anchors.bottom: parent.bottom
                                                anchors.horizontalCenter: parent.horizontalCenter
                                                width: 4
                                                height: Math.max(2, (modelData.rx / dash.netHistoryMax) * parent.parent.height)
                                                radius: 2
                                                color: dash.palette.color6
                                                x: -3
                                            }
                                            Rectangle {
                                                anchors.bottom: parent.bottom
                                                anchors.horizontalCenter: parent.horizontalCenter
                                                width: 4
                                                height: Math.max(2, (modelData.tx / dash.netHistoryMax) * parent.parent.height)
                                                radius: 2
                                                color: dash.palette.color3
                                                x: 3
                                            }
                                        }
                                    }
                                }
                                Text {
                                    anchors.centerIn: parent
                                    visible: dash.netHistory.length === 0
                                    text: dash.isGerman ? "sammle Daten…" : "gathering data…"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 10
                                    color: dash.palette.color8
                                }
                            }
                        }
                    }

                    Text {
                        text: dash.isGerman ? "SPEICHERPOOLS" : "STORAGE POOLS"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                        font.bold: true
                        color: dash.palette.color8
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 6
                        Repeater {
                            model: targetBar.serverDiskMounts
                            delegate: Rectangle {
                                required property var modelData
                                Layout.fillWidth: true
                                Layout.preferredHeight: 54
                                radius: 8
                                color: dash.argb(dash.palette.pill_color, dash.popupOpacity)

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 8
                                    spacing: 3
                                    RowLayout {
                                        Layout.fillWidth: true
                                        Text {
                                            Layout.fillWidth: true
                                            text: modelData.path + (modelData.device ? "  (" + modelData.device + ")" : "")
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 11
                                            color: dash.palette.foreground
                                            elide: Text.ElideRight
                                        }
                                        Text {
                                            text: modelData.pct + "%"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 11
                                            color: dash.palette.color8
                                        }
                                    }
                                    Rectangle {
                                        Layout.fillWidth: true
                                        height: 6
                                        radius: 3
                                        color: dash.argb(dash.palette.bar_color, 0.6)
                                        Rectangle {
                                            width: parent.width * Math.min(1, modelData.pct / 100)
                                            height: parent.height
                                            radius: 3
                                            color: modelData.pct >= 90 ? dash.palette.color1 : dash.palette.accent
                                        }
                                    }
                                    Text {
                                        text: modelData.used.toFixed(0) + " / " + modelData.total.toFixed(0) + " GiB · R " +
                                              Math.round(modelData.readKBps) + " KB/s · W " + Math.round(modelData.writeKBps) + " KB/s"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        color: dash.palette.color8
                                    }
                                }
                            }
                        }
                    }

                    Item { Layout.fillHeight: true }
                }

                // ===== RIGHT: services + logs =====
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    spacing: 10

                    Text {
                        text: dash.servicesKind === "docker" ? (dash.isGerman ? "DOCKER-DIENSTE" : "DOCKER SERVICES")
                            : dash.servicesKind === "minecraft" ? (dash.isGerman ? "MINECRAFT-SERVER" : "MINECRAFT SERVERS")
                            : (dash.isGerman ? "DIENSTE" : "SERVICES")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                        font.bold: true
                        color: dash.palette.color8
                    }

                    Flickable {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 230
                        clip: true
                        contentHeight: servicesGrid.implicitHeight
                        boundsBehavior: Flickable.StopAtBounds

                        GridLayout {
                            id: servicesGrid
                            width: parent.width
                            columns: 2
                            columnSpacing: 8
                            rowSpacing: 8

                            Repeater {
                                model: dash.servicesList
                                delegate: Rectangle {
                                    required property var modelData
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 32
                                    radius: 8
                                    color: dash.argb(dash.palette.pill_color, dash.popupOpacity)
                                    RowLayout {
                                        anchors.fill: parent
                                        anchors.margins: 8
                                        spacing: 6
                                        Rectangle { width: 7; height: 7; radius: 3.5; color: dash.statusColor(modelData.status) }
                                        Text {
                                            Layout.fillWidth: true
                                            text: modelData.name
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 10
                                            color: dash.palette.foreground
                                            elide: Text.ElideRight
                                        }
                                    }
                                }
                            }
                        }
                    }
                    Text {
                        visible: dash.servicesList.length === 0
                        text: dash.isGerman ? "keine Dienste gefunden" : "no services found"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        color: dash.palette.color8
                    }

                    Text {
                        text: dash.isGerman ? "SYSTEM-LOGS & JOURNALCTL" : "SYSTEM LOGS & JOURNALCTL"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                        font.bold: true
                        color: dash.palette.color8
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        radius: 10
                        color: dash.argb(dash.palette.bar_color, 0.85)
                        border.width: 1
                        border.color: dash.palette.color8
                        clip: true

                        Flickable {
                            id: logsFlick
                            anchors.fill: parent
                            anchors.margins: 8
                            contentWidth: width
                            contentHeight: logsTextItem.implicitHeight
                            clip: true
                            boundsBehavior: Flickable.StopAtBounds

                            onContentHeightChanged: logsFlick.contentY = Math.max(0, logsFlick.contentHeight - logsFlick.height)

                            Text {
                                id: logsTextItem
                                width: logsFlick.width
                                text: dash.logsText
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 9
                                color: dash.palette.color8
                                wrapMode: Text.Wrap
                            }
                        }
                    }
                }
            }

            // ---- footer ----
            RowLayout {
                Layout.fillWidth: true
                Text {
                    text: (dash.isGerman ? "Knoten: " : "Node: ") + dash.currentHost
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 10
                    color: dash.palette.color8
                }
                Item { Layout.fillWidth: true }
                Text {
                    text: targetBar.serverAvailable ? (dash.isGerman ? "Status: erreichbar" : "Status: reachable")
                        : (targetBar.serverLoading ? (dash.isGerman ? "Status: lade…" : "Status: loading…")
                        : (dash.isGerman ? "Status: nicht erreichbar" : "Status: unreachable"))
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 10
                    color: targetBar.serverAvailable ? dash.palette.color2 : dash.palette.color1
                }
            }
        }
    }
}
