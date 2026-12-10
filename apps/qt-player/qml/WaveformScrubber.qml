import QtQuick
import QtQuick.Controls

FocusScope {
    id: root

    required property var theme
    required property var peaks
    required property real positionSecs
    required property real durationSecs
    required property var formatTimeFn
    property bool interactive: true
    property bool loading: false
    property bool compact: false

    signal seekRequested(real targetSecs)

    readonly property bool canScrub: interactive && durationSecs > 0.0
    property bool dragging: false
    property real dragRatio: 0.0
    property bool hovering: false
    property real hoverRatio: 0.0
    // True when focus came from a mouse click; the focus ring is keyboard-only
    property bool mouseFocused: false

    onActiveFocusChanged: if (!activeFocus) mouseFocused = false

    readonly property real liveRatio: {
        if (dragging)
            return dragRatio
        if (durationSecs <= 0.0)
            return 0.0
        return Math.max(0.0, Math.min(1.0, positionSecs / durationSecs))
    }

    readonly property real displaySecs: dragging
        ? dragRatio * durationSecs
        : positionSecs

    implicitHeight: compact ? 38 : 34
    activeFocusOnTab: canScrub

    Accessible.role: Accessible.Slider
    Accessible.name: qsTr("Playback position waveform scrubber")
    Accessible.description: canScrub
        ? qsTr("%1 of %2. Use Left and Right arrow keys to seek.").arg(formatTimeFn(displaySecs)).arg(formatTimeFn(durationSecs))
        : qsTr("No track loaded")
    Accessible.focusable: canScrub

    Keys.onLeftPressed: function(event) {
        if (!canScrub) return
        var step = (event.modifiers & Qt.ShiftModifier) ? 15.0 : 5.0
        root.seekRequested(Math.max(0.0, positionSecs - step))
        event.accepted = true
    }

    Keys.onRightPressed: function(event) {
        if (!canScrub) return
        var step = (event.modifiers & Qt.ShiftModifier) ? 15.0 : 5.0
        root.seekRequested(Math.min(durationSecs, positionSecs + step))
        event.accepted = true
    }

    Keys.onPressed: function(event) {
        if (!canScrub) return
        if (event.key === Qt.Key_Home) {
            root.seekRequested(0.0)
            event.accepted = true
        } else if (event.key === Qt.Key_End) {
            root.seekRequested(Math.max(0.0, durationSecs - 0.5))
            event.accepted = true
        }
    }

    onPeaksChanged: waveCanvas.requestPaint()
    onLiveRatioChanged: waveCanvas.requestPaint()
    onHoveringChanged: waveCanvas.requestPaint()
    onHoverRatioChanged: waveCanvas.requestPaint()
    onLoadingChanged: waveCanvas.requestPaint()

    Connections {
        target: root.theme
        function onModeChanged() {
            waveCanvas.requestPaint()
        }
        // Cover-art accent drifting between songs
        function onWaveformPlayedChanged() {
            waveCanvas.requestPaint()
        }
        function onWaveformPlayedAltChanged() {
            waveCanvas.requestPaint()
        }
    }

    // Subtle keyboard focus ring
    Rectangle {
        anchors.fill: parent
        radius: 6
        color: "transparent"
        readonly property bool showRing: root.activeFocus && !root.mouseFocused
        border.color: showRing ? root.theme.focusRing : "transparent"
        border.width: showRing ? 2 : 0
    }

    Canvas {
        id: waveCanvas
        anchors.fill: parent
        anchors.leftMargin: 4
        anchors.rightMargin: 4
        anchors.topMargin: 3
        anchors.bottomMargin: 3

        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()

        onPaint: {
            var ctx = getContext("2d")
            ctx.reset()

            var w = width
            var h = height
            if (w <= 4 || h <= 4)
                return

            var playedX = w * root.liveRatio
            var playedFill = ctx.createLinearGradient(0, 0, w, 0)
            playedFill.addColorStop(0.0, root.theme.waveformPlayed)
            playedFill.addColorStop(1.0, root.theme.waveformPlayedAlt)
            var hasPeaks = root.peaks && root.peaks.length >= 4
            var centerY = h * 0.5

            if (!hasPeaks) {
                // Sleek fallback linear track while waveform decodes or when idle
                var trackH = root.compact ? 6 : 5
                var trackY = centerY - trackH * 0.5
                ctx.fillStyle = root.theme.waveformUnplayed
                ctx.fillRect(0, trackY, w, trackH)

                if (root.hovering && root.canScrub) {
                    var hoverW = w * root.hoverRatio
                    ctx.fillStyle = root.theme.waveformHover
                    ctx.globalAlpha = 0.35
                    ctx.fillRect(0, trackY, hoverW, trackH)
                    ctx.globalAlpha = 1.0
                }

                if (playedX > 0) {
                    ctx.fillStyle = playedFill
                    ctx.fillRect(0, trackY, playedX, trackH)
                }

                if (root.canScrub) {
                    ctx.fillStyle = root.theme.waveformPlayhead
                    ctx.beginPath()
                    ctx.arc(Math.max(4, Math.min(w - 4, playedX)), centerY, root.compact ? 6 : 5, 0, Math.PI * 2)
                    ctx.fill()
                }
                return
            }

            // Render real normalized audio waveform bars
            var n = root.peaks.length
            var gap = w > 320 ? 1.5 : 1.0
            var barW = Math.max(1.5, (w - gap * (n - 1)) / n)
            var step = (w - barW) / Math.max(1, n - 1)
            var minBarH = 3.0
            var maxBarH = h - 4.0

            for (var i = 0; i < n; i++) {
                var amp = Math.max(0.0, Math.min(1.0, root.peaks[i]))
                var barH = minBarH + Math.pow(amp, 0.78) * (maxBarH - minBarH)
                var x = i * step
                var y = centerY - barH * 0.5
                var barRatio = (x + barW * 0.5) / w

                if (barRatio <= root.liveRatio) {
                    ctx.fillStyle = playedFill
                } else if (root.hovering && root.canScrub && barRatio <= root.hoverRatio) {
                    ctx.fillStyle = root.theme.waveformHover
                } else {
                    ctx.fillStyle = root.theme.waveformUnplayed
                }

                ctx.fillRect(x, y, barW, barH)
            }

            // Crisp playhead marker
            if (root.canScrub) {
                var headX = Math.max(1, Math.min(w - 2, playedX))
                ctx.fillStyle = root.theme.waveformPlayhead
                ctx.fillRect(headX - 1, 1, 2, h - 2)
            }
        }
    }

    // Hover / drag timestamp tooltip pill
    Rectangle {
        visible: root.canScrub && (root.hovering || root.dragging)
        x: Math.max(0, Math.min(root.width - width, (root.dragging ? root.dragRatio : root.hoverRatio) * root.width - width * 0.5))
        y: -height - 4
        radius: 5
        color: root.theme.bgElevated
        border.color: root.theme.borderAccent
        border.width: 1
        implicitWidth: previewLbl.implicitWidth + 12
        implicitHeight: previewLbl.implicitHeight + 6
        z: 20

        Label {
            id: previewLbl
            anchors.centerIn: parent
            text: root.formatTimeFn((root.dragging ? root.dragRatio : root.hoverRatio) * root.durationSecs)
            color: root.theme.textPrimary
            font.pixelSize: 11
            font.family: "monospace"
        }
    }

    MouseArea {
        id: scrubMouse
        anchors.fill: parent
        enabled: root.canScrub
        hoverEnabled: true
        cursorShape: root.canScrub ? Qt.PointingHandCursor : Qt.ArrowCursor

        function ratioForX(mx) {
            if (width <= 0) return 0.0
            return Math.max(0.0, Math.min(1.0, mx / width))
        }

        onEntered: root.hovering = true
        onExited: root.hovering = false
        onPositionChanged: function(mouse) {
            var r = ratioForX(mouse.x)
            root.hoverRatio = r
            if (pressed) {
                root.dragRatio = r
            }
        }
        onPressed: function(mouse) {
            root.mouseFocused = true
            root.forceActiveFocus(Qt.MouseFocusReason)
            root.dragging = true
            root.dragRatio = ratioForX(mouse.x)
        }
        onReleased: function(mouse) {
            if (root.dragging) {
                var target = ratioForX(mouse.x) * root.durationSecs
                root.dragging = false
                root.seekRequested(target)
            }
        }
        onCanceled: {
            root.dragging = false
        }
    }
}
