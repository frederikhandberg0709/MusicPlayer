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
    // Bars ahead of the playhead and the hover preview; override over colorful backdrops.
    property color unplayedColor: theme.waveformUnplayed
    property color hoverColor: theme.waveformHover

    signal seekRequested(real targetSecs)

    readonly property bool canScrub: interactive && durationSecs > 0.0
    property bool dragging: false
    property real dragRatio: 0.0
    property bool hovering: false
    property real hoverRatio: 0.0
    // The focus ring is keyboard-only: a click sets this, and it is cleared
    // only when focus moves elsewhere *inside* the window. Losing focus
    // because the whole window/app was deactivated keeps it, so returning
    // to the app doesn't light up the ring.
    property bool mouseFocused: false

    function clearMouseFocusIfMovedWithinWindow() {
        if (!root.activeFocus && root.Window.active)
            root.mouseFocused = false
    }
    // Deferred so window deactivation has settled before we look.
    onActiveFocusChanged: if (!activeFocus) Qt.callLater(clearMouseFocusIfMovedWithinWindow)

    readonly property real targetRatio: {
        if (dragging)
            return dragRatio
        if (durationSecs <= 0.0)
            return 0.0
        return Math.max(0.0, Math.min(1.0, positionSecs / durationSecs))
    }

    // What is drawn. Follows targetRatio directly during playback and drags,
    // but glides across big jumps (song switch, keyboard seek).
    property real liveRatio: targetRatio
    onTargetRatioChanged: {
        if (!dragging && Math.abs(targetRatio - liveRatio) > 0.02) {
            ratioAnim.to = targetRatio
            ratioAnim.restart()
        } else if (!ratioAnim.running || dragging) {
            ratioAnim.stop()
            liveRatio = targetRatio
        } else {
            ratioAnim.to = targetRatio
        }
    }
    NumberAnimation {
        id: ratioAnim
        target: root
        property: "liveRatio"
        duration: 320
        easing.type: Easing.OutCubic
    }

    // ── Waveform morph ────────────────────────────────────────────────
    // Bars interpolate from the shape on screen to the new one. When peaks
    // are cleared (a new song is decoding) the bars settle into the flat
    // track after a short grace period, then grow into the new waveform.
    readonly property int flatBarCount: 120
    property var morphFrom: []
    property var morphTo: []
    property real flatFrom: 1.0
    property real flatTo: 1.0
    property real morph: 1.0
    readonly property real flatMix: flatFrom + (flatTo - flatFrom) * morph

    function resample(src, count) {
        var out = new Array(count)
        if (!src || src.length === 0) {
            for (var z = 0; z < count; z++) out[z] = 0.0
            return out
        }
        if (src.length === count)
            return src.slice()
        for (var i = 0; i < count; i++) {
            var t = count > 1 ? i * (src.length - 1) / (count - 1) : 0
            var a = Math.floor(t)
            var b = Math.min(src.length - 1, a + 1)
            out[i] = src[a] + (src[b] - src[a]) * (t - a)
        }
        return out
    }

    function shownHeights() {
        var n = morphTo.length
        if (morph >= 1.0 || morphFrom.length !== n)
            return morphTo
        var out = new Array(n)
        for (var i = 0; i < n; i++)
            out[i] = morphFrom[i] + (morphTo[i] - morphFrom[i]) * morph
        return out
    }

    function morphTowards(target, flat) {
        var count = target.length
        var from = resample(shownHeights(), count)
        flatFrom = flatMix
        flatTo = flat ? 1.0 : 0.0
        morphFrom = from
        morphTo = target
        morph = 0.0
        morphAnim.restart()
    }

    function applyPeaks() {
        var valid = peaks && peaks.length >= 4
        if (valid) {
            collapseTimer.stop()
            var clamped = new Array(peaks.length)
            for (var i = 0; i < peaks.length; i++)
                clamped[i] = Math.max(0.0, Math.min(1.0, peaks[i]))
            morphTowards(clamped, false)
        } else if (morphTo.length === 0) {
            // First paint with nothing loaded: start flat, no animation.
            morphTo = resample([], flatBarCount)
            morphFrom = morphTo
            flatFrom = 1.0
            flatTo = 1.0
            morph = 1.0
        } else if (flatTo < 1.0) {
            collapseTimer.restart()
        }
    }

    Component.onCompleted: applyPeaks()

    Timer {
        id: collapseTimer
        // Fast decodes go straight from old waveform to new one.
        interval: 260
        onTriggered: root.morphTowards(root.resample([], root.morphTo.length || root.flatBarCount), true)
    }

    NumberAnimation {
        id: morphAnim
        target: root
        property: "morph"
        from: 0.0
        to: 1.0
        duration: 520
        easing.type: Easing.OutCubic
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

    onPeaksChanged: applyPeaks()
    onMorphChanged: waveCanvas.requestPaint()
    onLiveRatioChanged: waveCanvas.requestPaint()
    onHoveringChanged: waveCanvas.requestPaint()
    onHoverRatioChanged: waveCanvas.requestPaint()
    onLoadingChanged: waveCanvas.requestPaint()
    onUnplayedColorChanged: waveCanvas.requestPaint()
    onHoverColorChanged: waveCanvas.requestPaint()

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

        // Rasterize on the canvas's own thread: the bars are redrawn every frame while they
        // morph, the playhead glides and the cover colours fade, and painting them on the GUI
        // thread made that its biggest cost when skipping through tracks.
        renderStrategy: Canvas.Threaded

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
            var centerY = h * 0.5
            var flat = root.flatMix
            var showHover = root.hovering && root.canScrub

            // Flat track underneath; fades in as the bars collapse into it
            var trackH = root.compact ? 6 : 5
            var trackY = centerY - trackH * 0.5
            if (flat > 0.001) {
                ctx.globalAlpha = flat
                ctx.fillStyle = root.unplayedColor
                ctx.fillRect(0, trackY, w, trackH)
                if (showHover) {
                    ctx.fillStyle = root.hoverColor
                    ctx.globalAlpha = flat * 0.35
                    ctx.fillRect(0, trackY, w * root.hoverRatio, trackH)
                    ctx.globalAlpha = flat
                }
                if (playedX > 0) {
                    ctx.fillStyle = playedFill
                    ctx.fillRect(0, trackY, playedX, trackH)
                }
                ctx.globalAlpha = 1.0
            }

            // Bars: heights morph between waveforms, gaps close as they flatten
            var heights = root.shownHeights()
            var n = heights.length
            if (n > 0 && flat < 0.999) {
                var gap = (w > 320 ? 1.5 : 1.0) * (1.0 - flat)
                var barW = Math.max(1.5, (w - gap * (n - 1)) / n)
                var step = (w - barW) / Math.max(1, n - 1)
                var minBarH = 3.0 + (trackH - 3.0) * flat
                var maxBarH = h - 4.0

                ctx.globalAlpha = 1.0 - flat
                for (var i = 0; i < n; i++) {
                    var amp = heights[i]
                    var barH = minBarH + Math.pow(amp, 0.78) * (maxBarH - minBarH)
                    var x = i * step
                    var y = centerY - barH * 0.5
                    var barRatio = (x + barW * 0.5) / w

                    if (barRatio <= root.liveRatio) {
                        ctx.fillStyle = playedFill
                    } else if (showHover && barRatio <= root.hoverRatio) {
                        ctx.fillStyle = root.hoverColor
                    } else {
                        ctx.fillStyle = root.unplayedColor
                    }

                    ctx.fillRect(x, y, barW, barH)
                }
                ctx.globalAlpha = 1.0
            }

            if (root.canScrub) {
                ctx.fillStyle = root.theme.waveformPlayhead
                // Round knob on the flat track, crisp line over the waveform
                if (flat > 0.001) {
                    ctx.globalAlpha = flat
                    ctx.beginPath()
                    ctx.arc(Math.max(4, Math.min(w - 4, playedX)), centerY, root.compact ? 6 : 5, 0, Math.PI * 2)
                    ctx.fill()
                }
                if (flat < 0.999) {
                    ctx.globalAlpha = 1.0 - flat
                    var headX = Math.max(1, Math.min(w - 2, playedX))
                    ctx.fillRect(headX - 1, 1, 2, h - 2)
                }
                ctx.globalAlpha = 1.0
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
                // Seek first so the position is already updated when the drag
                // ratio is released; otherwise the playhead glides back and forth.
                root.seekRequested(target)
                root.dragging = false
            }
        }
        onCanceled: {
            root.dragging = false
        }
    }
}
