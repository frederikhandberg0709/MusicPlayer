import QtQuick

// Vector icon drawn in a 24x24 viewbox with 2px rounded strokes (lucide-style).
// Use this instead of emoji / Unicode symbols, which render inconsistently.
Canvas {
    id: root

    property string name: ""
    property color color: "#FFFFFF"
    property real strokeWidth: 2.0

    implicitWidth: 18
    implicitHeight: 18
    antialiasing: true
    Accessible.ignored: true

    onNameChanged: requestPaint()
    onColorChanged: requestPaint()
    onStrokeWidthChanged: requestPaint()
    onWidthChanged: requestPaint()
    onHeightChanged: requestPaint()

    function line(ctx, x1, y1, x2, y2) {
        ctx.beginPath()
        ctx.moveTo(x1, y1)
        ctx.lineTo(x2, y2)
        ctx.stroke()
    }

    function poly(ctx, pts, close, fill) {
        ctx.beginPath()
        ctx.moveTo(pts[0], pts[1])
        for (var i = 2; i < pts.length; i += 2)
            ctx.lineTo(pts[i], pts[i + 1])
        if (close)
            ctx.closePath()
        if (fill)
            ctx.fill()
        ctx.stroke()
    }

    function circle(ctx, cx, cy, r, fill) {
        ctx.beginPath()
        ctx.arc(cx, cy, r, 0, Math.PI * 2)
        if (fill)
            ctx.fill()
        else
            ctx.stroke()
    }

    function roundRect(ctx, x, y, w, h, r) {
        ctx.beginPath()
        ctx.moveTo(x + r, y)
        ctx.lineTo(x + w - r, y)
        ctx.quadraticCurveTo(x + w, y, x + w, y + r)
        ctx.lineTo(x + w, y + h - r)
        ctx.quadraticCurveTo(x + w, y + h, x + w - r, y + h)
        ctx.lineTo(x + r, y + h)
        ctx.quadraticCurveTo(x, y + h, x, y + h - r)
        ctx.lineTo(x, y + r)
        ctx.quadraticCurveTo(x, y, x + r, y)
        ctx.closePath()
        ctx.fill()
    }

    function speaker(ctx) {
        poly(ctx, [11, 5, 6, 9, 2.5, 9, 2.5, 15, 6, 15, 11, 19], true, false)
    }

    onPaint: {
        var ctx = getContext("2d")
        ctx.reset()
        if (width <= 0 || height <= 0)
            return
        var s = Math.min(width, height) / 24
        ctx.translate((width - 24 * s) / 2, (height - 24 * s) / 2)
        ctx.scale(s, s)
        ctx.strokeStyle = root.color
        ctx.fillStyle = root.color
        ctx.lineWidth = root.strokeWidth
        ctx.lineCap = "round"
        ctx.lineJoin = "round"

        switch (root.name) {
        case "play":
            ctx.lineWidth = 2.5
            poly(ctx, [7.5, 4.5, 19.5, 12, 7.5, 19.5], true, true)
            break
        case "pause":
            roundRect(ctx, 5.5, 4, 4.5, 16, 1.5)
            roundRect(ctx, 14, 4, 4.5, 16, 1.5)
            break
        case "stop":
            roundRect(ctx, 5.5, 5.5, 13, 13, 2.5)
            break
        case "previous":
            line(ctx, 5, 5, 5, 19)
            poly(ctx, [19, 5.5, 9, 12, 19, 18.5], true, true)
            break
        case "next":
            line(ctx, 19, 5, 19, 19)
            poly(ctx, [5, 5.5, 15, 12, 5, 18.5], true, true)
            break
        case "shuffle":
            ctx.beginPath()
            ctx.moveTo(3, 17); ctx.lineTo(6, 17)
            ctx.bezierCurveTo(10.5, 17, 12.5, 7, 17, 7); ctx.lineTo(21, 7)
            ctx.stroke()
            ctx.beginPath()
            ctx.moveTo(3, 7); ctx.lineTo(6, 7)
            ctx.bezierCurveTo(10.5, 7, 12.5, 17, 17, 17); ctx.lineTo(21, 17)
            ctx.stroke()
            poly(ctx, [18, 4, 21, 7, 18, 10], false, false)
            poly(ctx, [18, 14, 21, 17, 18, 20], false, false)
            break
        case "repeat":
        case "repeat-one":
            poly(ctx, [17, 2.5, 20.5, 6, 17, 9.5], false, false)
            ctx.beginPath()
            ctx.moveTo(3.5, 11); ctx.lineTo(3.5, 10)
            ctx.quadraticCurveTo(3.5, 6, 7.5, 6); ctx.lineTo(20.5, 6)
            ctx.stroke()
            poly(ctx, [7, 21.5, 3.5, 18, 7, 14.5], false, false)
            ctx.beginPath()
            ctx.moveTo(20.5, 13); ctx.lineTo(20.5, 14)
            ctx.quadraticCurveTo(20.5, 18, 16.5, 18); ctx.lineTo(3.5, 18)
            ctx.stroke()
            if (root.name === "repeat-one")
                poly(ctx, [11, 10.5, 12.5, 9.5, 12.5, 14.5], false, false)
            break
        case "queue":
            line(ctx, 3, 6, 16, 6)
            line(ctx, 3, 12, 12, 12)
            line(ctx, 3, 18, 12, 18)
            line(ctx, 21, 15, 21, 5)
            circle(ctx, 18.5, 16, 2.5, false)
            break
        case "playlists":
            roundRect(ctx, 3, 3, 8, 8, 2)
            line(ctx, 14, 5, 21, 5)
            line(ctx, 14, 9, 19, 9)
            line(ctx, 3, 15, 21, 15)
            line(ctx, 3, 20, 16, 20)
            break
        case "library":
        case "music":
            poly(ctx, [9, 18, 9, 5, 21, 3, 21, 16], false, false)
            circle(ctx, 6, 18, 3, false)
            circle(ctx, 18, 16, 3, false)
            break
        case "search":
            circle(ctx, 11, 11, 7, false)
            line(ctx, 21, 21, 16.2, 16.2)
            break
        case "equalizer":
            line(ctx, 4, 21, 4, 14); line(ctx, 4, 10, 4, 3)
            line(ctx, 12, 21, 12, 12); line(ctx, 12, 8, 12, 3)
            line(ctx, 20, 21, 20, 16); line(ctx, 20, 12, 20, 3)
            line(ctx, 1.5, 14, 6.5, 14)
            line(ctx, 9.5, 8, 14.5, 8)
            line(ctx, 17.5, 16, 22.5, 16)
            break
        case "volume":
            speaker(ctx)
            ctx.beginPath(); ctx.arc(12, 12, 4.5, -Math.PI / 4, Math.PI / 4); ctx.stroke()
            ctx.beginPath(); ctx.arc(12, 12, 8.5, -Math.PI / 4, Math.PI / 4); ctx.stroke()
            break
        case "volume-low":
            speaker(ctx)
            ctx.beginPath(); ctx.arc(12, 12, 4.5, -Math.PI / 4, Math.PI / 4); ctx.stroke()
            break
        case "mute":
            speaker(ctx)
            line(ctx, 22, 9, 16, 15)
            line(ctx, 16, 9, 22, 15)
            break
        case "settings":
            circle(ctx, 12, 12, 3, false)
            circle(ctx, 12, 12, 7, false)
            for (var k = 0; k < 8; k++) {
                var a = k * Math.PI / 4
                line(ctx, 12 + Math.cos(a) * 7, 12 + Math.sin(a) * 7, 12 + Math.cos(a) * 9.5, 12 + Math.sin(a) * 9.5)
            }
            break
        case "close":
            line(ctx, 6, 6, 18, 18)
            line(ctx, 18, 6, 6, 18)
            break
        case "more":
            circle(ctx, 5, 12, 1.8, true)
            circle(ctx, 12, 12, 1.8, true)
            circle(ctx, 19, 12, 1.8, true)
            break
        case "expand":
            poly(ctx, [15, 3, 21, 3, 21, 9], false, false)
            poly(ctx, [9, 21, 3, 21, 3, 15], false, false)
            line(ctx, 21, 3, 14, 10)
            line(ctx, 3, 21, 10, 14)
            break
        case "chevron-down":
            poly(ctx, [6, 9, 12, 15, 18, 9], false, false)
            break
        case "plus":
            line(ctx, 12, 5, 12, 19)
            line(ctx, 5, 12, 19, 12)
            break
        case "check":
            poly(ctx, [5, 12.5, 10, 17.5, 19, 7], false, false)
            break
        case "alert":
            poly(ctx, [12, 3.5, 21.5, 20, 2.5, 20], true, false)
            line(ctx, 12, 9.5, 12, 13.5)
            circle(ctx, 12, 16.8, 1.1, true)
            break
        case "sun":
            circle(ctx, 12, 12, 4, false)
            for (var r = 0; r < 8; r++) {
                var ra = r * Math.PI / 4
                line(ctx, 12 + Math.cos(ra) * 7.5, 12 + Math.sin(ra) * 7.5, 12 + Math.cos(ra) * 9.5, 12 + Math.sin(ra) * 9.5)
            }
            break
        case "moon":
            ctx.beginPath()
            // Crescent: outer disc minus a circle offset towards the top right
            ctx.arc(12, 12, 8.5, 0.06, 4.65, false)
            ctx.arc(16.5, 7.5, 6.4, 3.81, 0.898, true)
            ctx.closePath()
            ctx.stroke()
            break
        case "contrast":
            circle(ctx, 12, 12, 9, false)
            ctx.beginPath()
            ctx.arc(12, 12, 9, -Math.PI / 2, Math.PI / 2, false)
            ctx.closePath()
            ctx.fill()
            break
        case "gauge":
            ctx.beginPath()
            ctx.arc(12, 14, 9, Math.PI * 0.85, Math.PI * 2.15, false)
            ctx.stroke()
            line(ctx, 12, 14, 16.5, 9)
            circle(ctx, 12, 14, 1.6, true)
            break
        default:
            break
        }
    }
}
