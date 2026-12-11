import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtQuick.Layouts

// Full-screen Now Playing. The cover is the hero: it glows in its own colors over a
// full-bleed blur of itself. Art and controls sit side by side on wide windows and
// stack on narrow (mobile) ones.
Rectangle {
    id: root

    required property var player
    required property var theme
    // Unfilled tracks (waveform, volume rail) sit on the blurred cover, so they take its
    // color through translucency instead of an opaque gray. Light mode washes the backdrop
    // out to near-white, where white would vanish, so it uses black instead.
    readonly property color overlayTrackColor: theme.isLight ? Qt.rgba(0, 0, 0, 0.16) : Qt.rgba(1, 1, 1, 0.22)
    readonly property color overlayHoverColor: theme.isLight ? Qt.rgba(0, 0, 0, 0.30) : Qt.rgba(1, 1, 1, 0.42)
    property var queueState: ({})
    required property var waveformPeaks
    required property var formatTimeFn
    required property var formatAudioSpecFn
    required property var speedOptions
    property bool open: false

    // User effect settings, 0 (off) .. 1. 0.6 is the default look.
    property real blurStrength: 0.6
    property real glowStrength: 0.6
    readonly property real glowGain: glowStrength / 0.6

    // Apple Music / iOS convention: swipe left = next track, swipe right = previous track.
    property bool swipeLeftForNext: true

    signal closeRequested()
    signal openQueueRequested()
    signal openEqualizerRequested()
    signal muteToggled()
    signal volumeMoved(real value)

    // The sheet's offset from the top of the window while it is shown: follows the fingers
    // during a swipe down and is driven by `sheetSpring` when it opens, closes or springs back.
    property real dragDismissY: 0.0
    // On screen (open, or still sliding away after closing). Set only by the open/close logic.
    property bool sheetShown: false
    property bool instantClose: false
    // While closed: how far the mini player's swipe-up has pulled this up from the bottom edge,
    // and how fast (px/s, upwards) it was moving when the fingers let go.
    property real pullUpDistance: 0.0
    property real pullUpVelocity: 0.0

    readonly property real hostHeight: parent ? parent.height : 1000
    // How much of the window the sheet covers, 0..1. Main.qml dims the page underneath by it.
    readonly property real coverage: visible ? Math.max(0, Math.min(1, 1 - y / Math.max(1, hostHeight))) : 0
    // A closing sheet aims a little past the bottom edge so it leaves the window still moving,
    // instead of creeping over the last few pixels.
    readonly property real sheetExitY: hostHeight + Math.max(24, hostHeight * 0.08)

    readonly property bool wide: width >= 820 && width > height * 1.15
    readonly property string artUrl: player.currentArtworkUrl || ""

    // ── Track data for the three-card artwork carousel ──
    readonly property var currentInfo: player.hasTrack
        ? ({
            id: player.currentTrackId,
            title: player.currentTitle,
            artist: player.currentArtist,
            album: player.currentAlbum,
            artworkUrl: player.currentArtworkUrl
        })
        : null
    readonly property var previousInfo: queueState && queueState.previous ? queueState.previous : null
    readonly property var nextInfo: {
        if (!queueState) return null
        if (queueState.upNext && queueState.upNext.length > 0) return queueState.upNext[0]
        if (queueState.upcoming && queueState.upcoming.length > 0) return queueState.upcoming[0]
        return null
    }
    readonly property bool hasNext: nextInfo !== null || player.canGoNext
    readonly property bool hasPrevious: previousInfo !== null

    property var cardRoles: ["prev", "cur", "next"]
    property var cardInfos: [null, null, null]
    property bool swipeSettling: false
    property real swipeX: 0.0
    readonly property int nextSide: swipeLeftForNext ? 1 : -1
    // Wide: covers slide inside a window this much wider than the cover on each side; the
    // extra room is where they feather out, so the cover at rest is never faded.
    readonly property real artFeather: 48
    readonly property real artPageWidth: Math.max(1, root.wide ? content.artSize + 2 * artFeather : root.width)
    readonly property real dismissThreshold: Math.min(140, Math.max(80, height * 0.2))

    function infoFor(role) {
        if (role === "cur") return currentInfo
        if (role === "next") return nextInfo
        return previousInfo
    }

    function syncCards() {
        if (swipeSettling) return
        var infos = []
        for (var i = 0; i < cardRoles.length; i++)
            infos.push(infoFor(cardRoles[i]))
        cardInfos = infos
    }

    onCurrentInfoChanged: syncCards()
    onPreviousInfoChanged: syncCards()
    onNextInfoChanged: syncCards()
    Component.onCompleted: {
        sheetShown = open
        syncCards()
    }

    onOpenChanged: {
        if (open) {
            swipeSpring.stop()
            swipeSpring.pendingAction = ""
            swipeSettling = false
            swipeX = 0
            syncCards()
            // Rise from wherever the sheet is: still sliding away, pulled up by the mini player
            // (carrying on at the speed it was thrown), or tucked below the window.
            var v0 = 0
            if (sheetSpring.running) {
                v0 = sheetSpring.velocity
            } else {
                var pulled = pullUpDistance > 0.5
                dragDismissY = Math.max(0, hostHeight - (pulled ? pullUpDistance : 0))
                v0 = pulled ? -Math.max(0, pullUpVelocity) : 0
            }
            sheetShown = true
            settleSheetTo(0, v0, false)
        } else if (instantClose || !sheetShown) {
            // A swipe already carried the sheet off screen.
            sheetSpring.stop()
            sheetShown = false
            dragDismissY = 0
        } else if (!(sheetSpring.running && sheetSpring.closing)) {
            // Minimize button, Escape, navigation: slide away from wherever the sheet is.
            // A trackpad drag in progress no longer owns it.
            gestureArea.resetWheel()
            settleSheetTo(sheetExitY, sheetSpring.running ? sheetSpring.velocity : 0, true)
        }
    }

    function slotOf(role) {
        if (role === "cur") return 0
        return role === "next" ? nextSide : -nextSide
    }

    function rubberBand(offset, dimension) {
        var d = Math.max(1, dimension)
        var mag = (1.0 - 1.0 / (Math.abs(offset) * 0.55 / d + 1.0)) * d
        return offset < 0 ? -mag : mag
    }

    // Inverse of rubberBand(): the raw drag that puts the cover at `offset`.
    function unRubberBand(offset, dimension) {
        var d = Math.max(1, dimension)
        var m = Math.min(Math.abs(offset) / d, 0.99)
        var raw = (1.0 / (1.0 - m) - 1.0) * d / 0.55
        return offset < 0 ? -raw : raw
    }

    // The raw drag that puts the cover at `offset` (offsets past the last track are rubber-banded).
    function rawSwipeFor(offset) {
        return canGo(directionFor(offset)) ? offset : unRubberBand(offset, artPageWidth)
    }

    function directionFor(dx) {
        if (dx === 0) return ""
        return (dx < 0) === (nextSide > 0) ? "next" : "prev"
    }

    function canGo(direction) {
        return direction === "next" ? hasNext : direction === "prev" ? hasPrevious : false
    }

    // Where a released swipe goes: "next"/"prev" to change track, "" to spring back.
    // Past a quarter page or flicked towards a neighbour commits; flicked back cancels.
    function swipeDecision(offset, velocity) {
        var dir = directionFor(offset)
        if (!canGo(dir)) return ""
        var flick = 300
        if (velocity * offset < 0 && Math.abs(velocity) > flick) return ""
        if (velocity * offset > 0 && Math.abs(velocity) > flick) return dir
        return Math.abs(offset) > artPageWidth * 0.25 ? dir : ""
    }

    function releaseSwipe(velocity) {
        // Past the last track the drag is rubber-banded, so the raw finger speed would fling it
        // further out; it just springs back.
        if (!canGo(directionFor(swipeX)) && velocity * swipeX > 0)
            velocity = 0
        var dir = swipeDecision(swipeX, velocity)
        if (dir !== "")
            settleSwipeTo(swipeX < 0 ? -artPageWidth : artPageWidth, velocity, dir)
        else
            settleSwipeTo(0, velocity, "")
    }

    // Critically damped spring that picks up the gesture's velocity (px/s), so the cover keeps
    // moving at the speed the fingers left it and eases in without a seam or an overshoot.
    function settleSwipeTo(target, velocity, action) {
        var x0 = swipeX - target
        var v0 = velocity
        var omega = swipeSpring.baseOmega
        if (Math.abs(x0) > 0.5 && v0 * x0 < 0) {
            // Thrown towards the target: stiffen just enough to land without overshooting.
            omega = Math.min(swipeSpring.maxOmega, Math.max(omega, Math.abs(v0 / x0)))
            if (Math.abs(v0) > omega * Math.abs(x0))
                v0 = -omega * x0
        }
        swipeSpring.stop()
        swipeSpring.pendingAction = action
        swipeSpring.target = target
        swipeSpring.x0 = x0
        swipeSpring.v0 = v0
        swipeSpring.omega = omega
        swipeSpring.t = 0
        swipeSettling = true
        swipeSpring.start()
    }

    // Rotates the cards so the one that slid in becomes current and starts that track.
    // `swipeX` shifts by a page in the same step, so nothing moves on screen.
    function commitSwipe(action) {
        var other = action === "next" ? "prev" : "next"
        var roles = []
        for (var i = 0; i < cardRoles.length; i++) {
            var r = cardRoles[i]
            roles.push(r === action ? "cur" : r === "cur" ? other : action)
        }
        cardRoles = roles
        swipeX += (action === "next" ? nextSide : -nextSide) * artPageWidth
        if (Math.abs(swipeX) < 0.5)
            swipeX = 0
        if (action === "next")
            player.nextTrack()
        else
            player.skipToPreviousTrack()
    }

    function finishSwipeSettle() {
        var action = swipeSpring.pendingAction
        swipeSpring.pendingAction = ""
        swipeX = swipeSpring.target
        if (action === "next" || action === "prev")
            commitSwipe(action)
        swipeX = 0
        swipeSettling = false
        syncCards()
    }

    // A new gesture caught a cover mid-settle: hold it where it is instead of jumping it to the
    // end. A pending track change happens now, so the new gesture works on the new track.
    function grabSwipe() {
        if (!swipeSpring.running && !swipeSettling) return
        swipeSpring.stop()
        var action = swipeSpring.pendingAction
        swipeSpring.pendingAction = ""
        if (action === "next" || action === "prev")
            commitSwipe(action)
        swipeSettling = false
        syncCards()
    }

    // ── Wheel capture ──
    // Qt sends each scroll event to whatever is under the pointer. A swipe down drags the
    // player down with it, uncovering the top of the window, so once the player slid below
    // the pointer the rest of the swipe would scroll the view underneath (e.g. the Library
    // list). After the lift, the fingers' inertia (or more mouse-wheel ticks) would do the
    // same while the player settles or after it has closed.
    //
    // So while a scroll gesture belongs to the player, Main.qml lays a wheel-only layer over
    // the whole window and hands its events to routeWheel(): live gesture events go to the
    // player's own handler, leftovers after a vertical swipe are swallowed.
    //
    // The swallowing lasts until the sheet has come to rest (or slid out, plus a short grace
    // period) and only ends between gestures. The page underneath scrolls on any update or
    // momentum event that reaches it, so the tail of a gesture must never leak through.
    // That includes the light touch a hand often makes on the trackpad right after a flick.
    property bool absorbingWheel: false
    // A swallowed gesture (or a run of mouse-wheel ticks) is still going.
    property bool absorbMidGesture: false
    readonly property bool capturingWheel: absorbingWheel
        || (open && (gestureArea.wheelTouching || gestureArea.wheelAxis !== ""))

    function routeWheel(wheel) {
        if (absorbingWheel)
            absorbWheel(wheel)
        else
            gestureArea.handleWheel(wheel)
    }

    // `mouseWheel`: phaseless ticks, whose run ends on a short pause rather than an end event.
    function startAbsorbingWheel(mouseWheel) {
        absorbingWheel = true
        absorbMidGesture = true
        absorbIdle.interval = mouseWheel ? 300 : 1200
        absorbIdle.restart()
    }

    function stopAbsorbingWheel() {
        absorbingWheel = false
        absorbMidGesture = false
        absorbIdle.stop()
        absorbGrace.stop()
    }

    // Lets go once nothing is left to protect: no swallowed gesture in progress, the sheet at
    // rest, and the grace period after it slid out over.
    function maybeStopAbsorbingWheel() {
        if (absorbingWheel && !absorbMidGesture && !sheetSpring.running && !absorbGrace.running)
            stopAbsorbingWheel()
    }

    function absorbWheel(wheel) {
        if (wheel.phase === Qt.ScrollBegin && open) {
            // Fingers down while the sheet is still on screen (sliding away or springing
            // back): the new gesture is the player's, so it can catch the sheet, wherever the
            // pointer is.
            stopAbsorbingWheel()
            gestureArea.handleWheel(wheel)
            return
        }
        if (wheel.phase === Qt.ScrollBegin && !absorbGrace.running && !sheetSpring.running) {
            // A fresh touch once the sheet is gone and settled belongs to the page again, even
            // if the last gesture's end never arrived.
            stopAbsorbingWheel()
            wheel.accepted = false
            return
        }
        // Everything else is swallowed whole, a new gesture just after the sheet left included.
        wheel.accepted = true
        if (wheel.phase === Qt.ScrollEnd) {
            absorbMidGesture = false
            absorbIdle.stop()
            maybeStopAbsorbingWheel()
        } else {
            absorbMidGesture = true
            // Inertia comes every frame and resting fingers send nothing, so a phased gesture
            // gets a long fallback in case its ScrollEnd never shows up. Mouse wheels have no
            // end event: a short pause ends their run.
            absorbIdle.interval = wheel.phase === Qt.NoScrollPhase ? 300 : 1200
            absorbIdle.restart()
        }
    }

    Timer {
        id: absorbIdle
        interval: 1200
        onTriggered: {
            root.absorbMidGesture = false
            root.maybeStopAbsorbingWheel()
        }
    }

    Timer {
        id: absorbGrace
        // After the sheet slid out: long enough to cover the hand settling back on the trackpad.
        interval: 250
        onTriggered: root.maybeStopAbsorbingWheel()
    }

    // ── Sheet motion ──
    // Released partway down: flicked down (or let go past the threshold) closes, flicked back
    // up stays open.
    function releaseSheet(velocity) {
        var close = (velocity > 500 && dragDismissY > 24)
            || (dragDismissY > dismissThreshold && velocity > -300)
        if (close)
            settleSheetTo(sheetExitY, velocity, true)
        else
            settleSheetTo(0, velocity, false)
    }

    // Moves the sheet with a critically damped spring that starts at the gesture's velocity
    // (px/s), so it carries on exactly as the fingers left it: no jump, no sudden lurch, and
    // a soft landing when it comes back up.
    function settleSheetTo(target, velocity, closing) {
        // A wild velocity estimate (a jittery last sample) must not fling the sheet out of sight.
        var v0 = Math.max(-sheetSpring.maxSpeed, Math.min(sheetSpring.maxSpeed, velocity))
        // A thrown sheet aims further out, so it keeps some of its momentum as it leaves
        // instead of braking towards the edge; a gentle release still takes ~0.3 s.
        if (closing)
            target = Math.max(target, hostHeight + Math.max(0, v0) * 0.05)
        var x0 = dragDismissY - target
        var omega = sheetSpring.baseOmega
        if (!closing && Math.abs(x0) > 0.5 && v0 * x0 < 0) {
            // Thrown towards the resting place: stiffen just enough to land without
            // overshooting past the top of the window.
            omega = Math.min(sheetSpring.maxOmega, Math.max(omega, Math.abs(v0 / x0)))
            if (Math.abs(v0) > omega * Math.abs(x0))
                v0 = -omega * x0
        }
        sheetSpring.closing = closing
        sheetSpring.target = target
        sheetSpring.x0 = x0
        sheetSpring.v0 = v0
        sheetSpring.omega = omega
        sheetSpring.t = 0
        sheetSpring.velocity = v0
        if (!sheetSpring.running)
            sheetSpring.start()
    }

    // A new vertical gesture caught the sheet mid-flight: hold it right where it is.
    function catchSheet() {
        sheetSpring.stop()
        sheetSpring.closing = false
        sheetSpring.velocity = 0
    }

    function finishSheetSettle() {
        if (!sheetSpring.closing) {
            dragDismissY = sheetSpring.target
            maybeStopAbsorbingWheel()
            return
        }
        sheetSpring.closing = false
        // Keep the page underneath out of the swipe's tail for a moment longer.
        if (absorbingWheel)
            absorbGrace.restart()
        if (open) {
            // Already off screen: close without another slide.
            instantClose = true
            closeRequested()
            instantClose = false
        }
        sheetShown = false
        dragDismissY = 0
    }

    FrameAnimation {
        id: swipeSpring
        // ~0.4 s response; a fast flick raises it (up to maxOmega) so it lands sooner.
        readonly property real baseOmega: 2 * Math.PI / 0.4
        readonly property real maxOmega: 48
        property string pendingAction: ""
        property real target: 0
        property real x0: 0
        property real v0: 0
        property real omega: baseOmega
        property real t: 0

        onTriggered: {
            // Capped so a stalled frame continues smoothly instead of skipping ahead.
            t += Math.min(frameTime, 1 / 30)
            var e = Math.exp(-omega * t)
            var b = v0 + omega * x0
            var x = (x0 + b * t) * e
            var v = (v0 - omega * b * t) * e
            if (Math.abs(x) < 0.4 && Math.abs(v) < 12) {
                stop()
                root.finishSwipeSettle()
            } else {
                root.swipeX = target + x
            }
        }
    }

    FrameAnimation {
        id: sheetSpring
        // ~0.45 s response: a close from rest leaves the window in about 0.3 s, an open
        // settles softly over the following moments.
        readonly property real baseOmega: 2 * Math.PI / 0.45
        readonly property real maxOmega: 40
        readonly property real maxSpeed: 5000
        // Runs out past the bottom edge (`sheetExitY`) and closes the moment it is off screen.
        property bool closing: false
        property real target: 0
        property real x0: 0
        property real v0: 0
        property real omega: baseOmega
        property real t: 0
        // Current speed in px/s, so an interrupted motion hands off without a seam.
        property real velocity: 0

        onTriggered: {
            // Capped so a stalled frame continues smoothly instead of skipping ahead.
            t += Math.min(frameTime, 1 / 30)
            var e = Math.exp(-omega * t)
            var b = v0 + omega * x0
            var x = (x0 + b * t) * e
            velocity = (v0 - omega * b * t) * e
            var pos = target + x
            var settled = Math.abs(x) < 0.4 && Math.abs(velocity) < 12
            if (settled || (closing && pos >= root.hostHeight)) {
                stop()
                root.finishSheetSettle()
            } else {
                root.dragDismissY = Math.max(0, pos)
            }
        }
    }

    color: root.theme.bgWindow
    clip: true

    visible: sheetShown || pullUpDistance > 0.5
    // Closed and at rest it sits just below the window (or rides the mini player's pull-up),
    // tracking the window height without animating, e.g. while the window gets its size.
    y: sheetShown
        ? Math.min(hostHeight, Math.max(0, dragDismissY))
        : Math.max(0, hostHeight - pullUpDistance)
    z: 50

    Accessible.role: Accessible.Dialog
    Accessible.name: qsTr("Full-screen Now Playing player")

    // ── Backdrop: the cover, blown up and blurred across the whole screen ──
    Item {
        id: backdropSource
        anchors.fill: parent
        visible: false

        CrossfadeImage {
            id: backdropImage
            anchors.fill: parent
            source: root.artUrl
            // Tiny source: the blur makes detail irrelevant and keeps this cheap.
            sourceSize: 64
            duration: 900
        }

        // Accent wash when there is no artwork. Opacity, never `visible`, inside an effect source.
        Rectangle {
            anchors.fill: parent
            opacity: backdropImage.hasImage ? 0.0 : 1.0
            Behavior on opacity { NumberAnimation { duration: 700; easing.type: Easing.OutCubic } }
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: root.theme.accent }
                GradientStop { position: 1.0; color: root.theme.accentAlt }
            }
        }
    }

    MultiEffect {
        anchors.fill: parent
        source: backdropSource
        visible: root.blurStrength > 0.001
        blurEnabled: true
        blur: 1.0
        blurMax: 64
        blurMultiplier: 1.5 + root.blurStrength
        saturation: 0.35
        opacity: Math.min(1.0, root.theme.backdropOpacity * 1.5 * (root.blurStrength / 0.6)
                          * (backdropImage.hasImage ? (root.player.playing ? 1.0 : 0.8) : 0.55))
        Behavior on opacity { NumberAnimation { duration: 700; easing.type: Easing.OutCubic } }
    }

    // Legibility scrim: settles back into the window color where the text and controls sit.
    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            orientation: root.wide ? Gradient.Horizontal : Gradient.Vertical
            GradientStop { position: 0.0; color: root.theme.withAlpha(root.theme.bgWindow, 0.10) }
            GradientStop { position: 0.45; color: root.theme.withAlpha(root.theme.bgWindow, 0.30) }
            GradientStop { position: 1.0; color: root.theme.withAlpha(root.theme.bgWindow, 0.72) }
        }
    }

    // Full-surface gesture layer sitting behind buttons/scrubbers/sliders:
    // - Swipe down anywhere non-interactive to dismiss the full-screen player.
    // - Swipe left/right anywhere non-interactive (or two-finger trackpad scroll) to skip tracks.
    MouseArea {
        id: gestureArea
        anchors.fill: parent
        hoverEnabled: true
        preventStealing: true

        property real startX: 0
        property real startY: 0
        property real baseSwipeX: 0
        property real baseDismissY: 0
        property string axis: "" // "", "x", "y", or "none"
        property var samples: []

        // Trackpad wheel gesture state
        property string wheelAxis: "" // "", "x", or "y"
        property real wheelRawX: 0
        property real wheelRawY: 0
        property bool wheelLocked: false
        // Fingers are on the trackpad (between ScrollBegin and the lift).
        property bool wheelTouching: false

        function scenePos(mx, my) {
            return root.parent ? gestureArea.mapToItem(root.parent, mx, my) : Qt.point(mx, my)
        }

        function addSample(px, py) {
            var now = Date.now()
            var s = samples
            s.push({ t: now, x: px, y: py })
            while (s.length > 2 && now - s[0].t > 100)
                s.shift()
            samples = s
        }

        function velocity() {
            if (samples.length < 2) return { x: 0, y: 0 }
            var a = samples[0]
            var b = samples[samples.length - 1]
            var dt = (b.t - a.t) / 1000
            if (dt <= 0) return { x: 0, y: 0 }
            return { x: (b.x - a.x) / dt, y: (b.y - a.y) / dt }
        }

        function horizontalOffset(dx) {
            var raw = baseSwipeX + dx
            if (root.canGo(root.directionFor(raw)))
                return Math.max(-root.artPageWidth, Math.min(root.artPageWidth, raw))
            return root.rubberBand(raw, root.artPageWidth)
        }

        onPressed: function(mouse) {
            // Only drag-swipe on touch screens (0 == Qt::MouseEventNotSynthesized); desktop uses trackpad scroll (onWheel).
            if (!root.open || mouse.source === undefined || mouse.source === 0) {
                mouse.accepted = false
                return
            }
            root.grabSwipe()
            var pt = scenePos(mouse.x, mouse.y)
            startX = pt.x
            startY = pt.y
            baseSwipeX = root.rawSwipeFor(root.swipeX)
            axis = ""
            samples = []
            addSample(pt.x, pt.y)
        }

        onPositionChanged: function(mouse) {
            if (!pressed || !root.open) return
            var pt = scenePos(mouse.x, mouse.y)
            addSample(pt.x, pt.y)
            var dx = pt.x - startX
            var dy = pt.y - startY

            if (axis === "") {
                var slop = (Qt.styleHints && Qt.styleHints.startDragDistance)
                    ? Qt.styleHints.startDragDistance
                    : 10
                if (Math.abs(dx) < slop && Math.abs(dy) < slop) return
                if (Math.abs(dx) >= Math.abs(dy)) axis = "x"
                // Upwards only grabs a sheet that is still on its way (it can be pushed back up).
                else axis = dy > 0 || root.dragDismissY > 0.5 ? "y" : "none"
                if (axis === "y") {
                    root.catchSheet()
                    baseDismissY = root.dragDismissY
                }
                startX = pt.x
                startY = pt.y
                dx = 0
                dy = 0
            }

            if (axis === "x") {
                root.swipeX = horizontalOffset(dx)
            } else if (axis === "y") {
                root.dragDismissY = Math.max(0, baseDismissY + dy)
            }
        }

        onReleased: function(mouse) {
            if (!root.open) {
                axis = ""
                return
            }
            var pt = scenePos(mouse.x, mouse.y)
            addSample(pt.x, pt.y)
            var v = velocity()

            if (axis === "x") {
                root.swipeX = horizontalOffset(pt.x - startX)
                root.releaseSwipe(v.x)
            } else if (axis === "y") {
                root.dragDismissY = Math.max(0, baseDismissY + (pt.y - startY))
                root.releaseSheet(v.y)
            }
            // A cover caught mid-settle by a touch that then didn't swipe sideways.
            if (axis !== "x" && root.swipeX !== 0 && !root.swipeSettling)
                root.releaseSwipe(0)

            axis = ""
        }

        onCanceled: {
            if (axis === "y" && root.open)
                root.settleSheetTo(0, 0, false)
            if (root.swipeX !== 0 && !root.swipeSettling)
                root.releaseSwipe(0)
            axis = ""
        }

        function resetWheel() {
            wheelTouching = false
            wheelLocked = false
            wheelAxis = ""
            wheelRawX = 0
            wheelRawY = 0
        }

        // Fingers lifted (or a phaseless wheel went idle): commit or snap back, like a touch release.
        function finishWheel(useVelocity) {
            var wasLocked = wheelLocked
            var prevAxis = wheelAxis
            var v = { x: 0, y: 0 }
            if (useVelocity) {
                addSample(wheelRawX, wheelRawY)
                v = velocity()
            }
            resetWheel()
            if (wasLocked) return

            if (prevAxis === "x" && root.swipeX !== 0) {
                root.releaseSwipe(v.x)
            } else if (prevAxis === "y" && root.dragDismissY !== 0) {
                // The player is not under the pointer for the rest of this gesture's inertia.
                root.startAbsorbingWheel(!useVelocity)
                root.releaseSheet(v.y)
            }
            // Also a gesture that grabbed a moving sheet without dragging it: the sheet may
            // not be under the pointer either.
            if (sheetSpring.running && !root.absorbingWheel)
                root.startAbsorbingWheel(!useVelocity)
            // A cover caught mid-settle by fingers that then didn't swipe sideways.
            if (prevAxis !== "x" && root.swipeX !== 0 && !root.swipeSettling)
                root.releaseSwipe(0)
        }

        onWheel: function(wheel) { handleWheel(wheel) }

        // Also called by Main.qml's wheel capture layer (see `capturingWheel`); uses only the
        // deltas, never the pointer position.
        function handleWheel(wheel) {
            if (pressed || !root.open) {
                wheel.accepted = false
                return
            }
            // Trackpads report phases, so the gesture lasts until the fingers lift, even while
            // they rest without moving. Plain mouse wheels have no phase and end on idle.
            //
            // On macOS, Qt holds back ScrollEnd when the lift turns into inertial scrolling: the
            // lift is not reported, the first momentum event arrives as a ScrollUpdate and
            // ScrollEnd only follows when the inertia has run out, up to a second later. So the
            // first ScrollMomentum is the lift. Qt can also send ScrollEnd at the lift and then
            // that stray momentum ScrollUpdate, which must not start a new gesture.
            var phased = wheel.phase !== Qt.NoScrollPhase
            if (wheel.phase === Qt.ScrollMomentum) {
                if (wheelTouching)
                    finishWheel(true)
                return
            }

            var dx = wheel.pixelDelta.x !== 0 ? wheel.pixelDelta.x : wheel.angleDelta.x / 4
            var dy = wheel.pixelDelta.y !== 0 ? wheel.pixelDelta.y : wheel.angleDelta.y / 4

            if (wheel.phase === Qt.ScrollBegin) {
                wheelIdle.stop()
                resetWheel()
                wheelTouching = true
                samples = []
                // Fingers down on a settling cover: catch it right there.
                root.grabSwipe()
            }
            if (wheel.phase === Qt.ScrollEnd) {
                wheelIdle.stop()
                if (wheelTouching)
                    finishWheel(true)
                return
            }
            if (phased && !wheelTouching) return
            if (dx === 0 && dy === 0) return

            if (!phased)
                wheelIdle.restart()
            if (wheelLocked) return

            if (wheelAxis === "") {
                if (Math.abs(dx) >= Math.abs(dy)) {
                    wheelAxis = "x"
                    root.grabSwipe()
                    // Continue from wherever the cover is (it may have been caught mid-settle).
                    wheelRawX = root.rawSwipeFor(root.swipeX)
                } else if (dy > 0 || root.dragDismissY > 0.5) {
                    // Upwards only grabs a sheet that is still on its way (it can be pushed back up).
                    wheelAxis = "y"
                    if (root.swipeX !== 0 && !root.swipeSettling)
                        root.releaseSwipe(0)
                    // Catch a sliding sheet where it is, rather than letting it finish (or
                    // jumping it back to the top), and carry on the drag from there.
                    root.catchSheet()
                    wheelRawY = root.dragDismissY
                } else {
                    return
                }
            }

            if (wheelAxis === "x") {
                // Direct Qt wheel delta matches Flickable and macOS natural scrolling:
                // two fingers left -> negative delta -> carousel moves left (next).
                wheelRawX += dx
                baseSwipeX = 0
                root.swipeX = horizontalOffset(wheelRawX)
                addSample(wheelRawX, wheelRawY)

                // Without a lift event to wait for, a phaseless wheel commits once past a quarter page.
                var dir = root.directionFor(root.swipeX)
                if (!phased && root.canGo(dir) && Math.abs(root.swipeX) > root.artPageWidth * 0.25) {
                    wheelLocked = true
                    wheelRawX = 0
                    var target = root.swipeX < 0 ? -root.artPageWidth : root.artPageWidth
                    root.settleSwipeTo(target, root.swipeX < 0 ? -1500 : 1500, dir)
                }
            } else if (wheelAxis === "y") {
                wheelRawY = Math.max(0, wheelRawY + dy)
                root.dragDismissY = wheelRawY
                addSample(wheelRawX, wheelRawY)
                if (!phased && root.dragDismissY > root.dismissThreshold) {
                    wheelLocked = true
                    wheelRawY = 0
                    root.startAbsorbingWheel(true)
                    root.settleSheetTo(root.sheetExitY, 1200, true)
                }
            }
        }

        Timer {
            id: wheelIdle
            interval: 160
            onTriggered: if (!gestureArea.pressed) gestureArea.finishWheel(false)
        }
    }

    // ── Header: minimize · audio format · theme ──
    Item {
        id: header
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.leftMargin: 16
        anchors.rightMargin: 16
        anchors.topMargin: 6
        height: 58

        Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            readonly property bool draggingDown: (gestureArea.pressed && gestureArea.axis === "y")
                || gestureArea.wheelAxis === "y"
                || (sheetSpring.running && sheetSpring.closing)
            readonly property bool headerHover: gestureArea.containsMouse && gestureArea.mouseY < 64
            width: draggingDown ? 48 : 36
            height: 4
            radius: 2
            color: root.theme.textMuted
            opacity: draggingDown ? 0.9 : (headerHover ? 0.6 : 0.35)
            Behavior on width { NumberAnimation { duration: 160; easing.type: Easing.OutBack } }
            Behavior on opacity { NumberAnimation { duration: 120 } }
        }

        IconButton {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: 4
            theme: root.theme
            size: 40
            iconSize: 20
            icon: "chevron-down"
            tooltip: qsTr("Minimize player")
            tooltipShortcut: "Escape"
            onClicked: root.closeRequested()
        }

        Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: 4
            visible: root.player.hasTrack
            width: Math.min(specLbl.implicitWidth + 24, parent.width - 120)
            height: 26
            radius: 13
            color: root.theme.bgChip
            border.color: root.theme.borderGlass
            border.width: 1

            Label {
                id: specLbl
                anchors.fill: parent
                anchors.leftMargin: 12
                anchors.rightMargin: 12
                verticalAlignment: Text.AlignVCenter
                horizontalAlignment: Text.AlignHCenter
                text: root.formatAudioSpecFn(root.player.currentFormat, root.player.sampleRate, root.player.channels)
                color: root.theme.textSecondary
                font.pixelSize: 11
                font.weight: Font.Medium
                font.letterSpacing: 0.3
                elide: Text.ElideRight
            }
        }

        IconButton {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: 4
            theme: root.theme
            size: 40
            iconSize: 18
            icon: root.theme.isLight ? "sun" : (root.theme.isOled ? "contrast" : "moon")
            tooltip: qsTr("Theme: %1 (click to switch)").arg(root.player.themeDisplayName)
            onClicked: root.player.cycleThemeMode()
        }
    }

    // ── Content: artwork + info / controls ──
    Item {
        id: content
        anchors.top: header.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.topMargin: root.wide ? 8 : 12
        anchors.leftMargin: root.wide ? 56 : 20
        anchors.rightMargin: root.wide ? 56 : 20
        anchors.bottomMargin: root.wide ? 48 : 24

        readonly property real gap: root.wide ? 64 : 28
        readonly property real infoWidth: root.wide
            ? Math.min(460, (width - gap) * 0.5)
            : Math.min(width, 520)
        readonly property real artSize: root.wide
            ? Math.max(0, Math.min(height, width - infoWidth - gap, 560))
            : Math.max(0, Math.min(width, height - info.implicitHeight - gap, 440))
        // Wide: art + info centered as one group. Narrow: art fills the space above the info.
        readonly property real groupX: root.wide ? (width - (artSize + gap + infoWidth)) / 2 : 0

        // Ambient glow behind the centered cover; dips subtly mid-swipe and blooms on settle.
        Item {
            id: artGlowFrame
            width: content.artSize
            height: width
            visible: width >= 80
            x: root.wide ? content.groupX : (content.width - width) / 2
            y: root.wide
               ? (content.height - height) / 2
               : Math.max(0, (content.height - info.implicitHeight - content.gap - height) / 2)

            scale: root.player.playing || !root.player.hasTrack ? 1.0 : 0.9
            Behavior on scale { NumberAnimation { duration: 520; easing.type: Easing.OutBack; easing.overshoot: 1.4 } }

            // Glow source: a blurred copy of the cover (or the accent gradient) bleeds out behind it.
            Item {
                id: glowSource
                anchors.fill: parent
                visible: false

                CrossfadeImage {
                    id: glowImage
                    anchors.fill: parent
                    source: root.artUrl
                    sourceSize: 96
                    duration: 700
                }

                Rectangle {
                    anchors.fill: parent
                    z: -1
                    radius: root.theme.radiusLg
                    opacity: glowImage.hasImage ? 0.0 : 1.0
                    Behavior on opacity { NumberAnimation { duration: 700; easing.type: Easing.InOutQuad } }
                    gradient: Gradient {
                        orientation: Gradient.Horizontal
                        GradientStop { position: 0.0; color: root.theme.accent }
                        GradientStop { position: 1.0; color: root.theme.accentAlt }
                    }
                }
            }

            MultiEffect {
                anchors.fill: parent
                anchors.leftMargin: -22
                anchors.rightMargin: -22
                anchors.topMargin: -6
                anchors.bottomMargin: -36
                source: glowSource
                visible: root.glowStrength > 0.001
                autoPaddingEnabled: true
                blurEnabled: true
                blur: 1.0
                blurMax: 64
                blurMultiplier: 1.2 + root.glowStrength
                saturation: 0.75
                brightness: 0.16 * Math.min(1.6, root.glowGain)
                readonly property real swipeDip: 1.0 - 0.55 * Math.min(1.0, Math.abs(root.swipeX) / root.artPageWidth)
                opacity: Math.min(1.0, root.glowGain * (root.player.playing ? 0.9 : 0.55)) * swipeDip
                Behavior on opacity { NumberAnimation { duration: 240; easing.type: Easing.OutCubic } }
            }
        }

        // Three-card artwork carousel: current cover plus previous/next covers sliding in on swipe.
        Item {
            id: artCarousel
            visible: content.artSize >= 80
            // Whole pixels, so the edge-fade layer below never resamples the covers.
            x: Math.round(root.wide ? content.groupX - root.artFeather : -content.anchors.leftMargin)
            y: Math.round(artGlowFrame.y - 20)
            width: root.wide ? content.artSize + 2 * root.artFeather : root.width
            height: content.artSize + 40

            readonly property real restX: artGlowFrame.x - x
            readonly property real restY: artGlowFrame.y - y
            readonly property bool sliding: Math.abs(root.swipeX) > 0.5 || root.swipeSettling

            // While sliding, covers fade out softly at the window edges instead of being cut.
            // The layer also does the clipping. It stays on while the player is shown: switching
            // it on as a swipe starts costs a frame right when the cover should start moving.
            layer.enabled: root.visible
            layer.effect: MultiEffect {
                maskEnabled: true
                maskSource: artEdgeMask
                // Turns the linear mask ramp into a smoothstep ease (defaults give a hard edge).
                maskThresholdMin: 0.5
                maskSpreadAtMin: 1.0
            }

            Repeater {
                model: 3

                delegate: Item {
                    id: coverSlide
                    required property int index
                    readonly property string role: root.cardRoles[index]
                    readonly property var info: root.cardInfos[index]
                    readonly property bool isCurrent: role === "cur"

                    width: content.artSize
                    height: width
                    x: artCarousel.restX + root.slotOf(role) * root.artPageWidth + root.swipeX
                    y: artCarousel.restY
                    // At rest only the current cover is shown; neighbour cards appear as you swipe.
                    visible: isCurrent || (Math.abs(root.swipeX) > 0.5 && info !== null
                        && x > -width && x < artCarousel.width)

                    // Playful breath: the cover settles back a little while paused.
                    scale: root.player.playing || !root.player.hasTrack ? 1.0 : 0.9
                    Behavior on scale { NumberAnimation { duration: 520; easing.type: Easing.OutBack; easing.overshoot: 1.4 } }

                    // 0 at rest in the centre .. 1 one full page away. Covers recede as they leave.
                    readonly property real travel: Math.min(1.0,
                        Math.abs(root.slotOf(role) * root.artPageWidth + root.swipeX) / root.artPageWidth)

                    ArtworkImage {
                        anchors.fill: parent
                        scale: 1.0 - 0.06 * coverSlide.travel
                        opacity: 1.0 - 0.35 * coverSlide.travel
                        theme: root.theme
                        source: coverSlide.info && coverSlide.info.artworkUrl ? coverSlide.info.artworkUrl : ""
                        radius: root.theme.radiusLg
                        sourceSize: 1024
                        crossfade: true
                        // Only the resting cover crossfades (track changed by a button, or its
                        // high-res art arrived); a neighbour swaps at once so it is never
                        // caught half-faded as it slides in.
                        fadeDuration: coverSlide.isCurrent && !root.swipeSettling ? 500 : 0
                    }
                }
            }
        }

        // Alpha ramp for the carousel's edge fade: transparent at the edges, opaque over the cover.
        Rectangle {
            id: artEdgeMask
            width: artCarousel.width
            height: artCarousel.height
            visible: false
            layer.enabled: true
            readonly property real fadeIn: artCarousel.restX / Math.max(1, width)
            readonly property real fadeOut: (artCarousel.restX + content.artSize) / Math.max(1, width)
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: "transparent" }
                GradientStop { position: artEdgeMask.fadeIn; color: "white" }
                GradientStop { position: artEdgeMask.fadeOut; color: "white" }
                GradientStop { position: 1.0; color: "transparent" }
            }
        }

        ColumnLayout {
            id: info
            width: content.infoWidth
            // Whole pixels: the scrolling labels render through a layer, which would blur
            // the text if it landed between pixels.
            x: Math.round(root.wide ? content.groupX + content.artSize + content.gap : (content.width - width) / 2)
            y: Math.round(root.wide ? (content.height - implicitHeight) / 2 : content.height - implicitHeight)
            spacing: 0

            // Title, artist, album carousel — locked 1:1 to each cover during horizontal swipes
            Item {
                id: titleCarousel
                Layout.fillWidth: true
                readonly property real pageStep: root.wide ? width + 24 : root.artPageWidth
                readonly property real slideOffset: root.wide
                    ? root.swipeX * (pageStep / root.artPageWidth)
                    : root.swipeX
                // Keep the layout height driven by the active track's text block (no jump mid-swipe).
                property real activeHeight: 68
                Layout.preferredHeight: activeHeight
                // Eases the odd height change (e.g. a track without an album line).
                Behavior on activeHeight { NumberAnimation { duration: 280; easing.type: Easing.OutCubic } }
                // Clip to the right column in wide mode; in narrow mode let text travel edge-to-edge with its cover.
                clip: root.wide && Math.abs(root.swipeX) > 0.5

                Repeater {
                    id: titleRepeater
                    model: 3

                    delegate: ColumnLayout {
                        id: titleSlide
                        required property int index
                        readonly property string role: root.cardRoles[index]
                        readonly property var info: root.cardInfos[index]
                        readonly property bool isCurrent: role === "cur"

                        width: titleCarousel.width
                        x: root.slotOf(role) * titleCarousel.pageStep + titleCarousel.slideOffset
                        y: Math.round((titleCarousel.height - implicitHeight) / 2)
                        spacing: 0
                        visible: isCurrent || (Math.abs(root.swipeX) > 0.5 && info !== null)

                        onImplicitHeightChanged: {
                            if (isCurrent && implicitHeight > 0)
                                titleCarousel.activeHeight = implicitHeight
                        }
                        onIsCurrentChanged: {
                            if (isCurrent && implicitHeight > 0)
                                titleCarousel.activeHeight = implicitHeight
                        }
                        Component.onCompleted: {
                            if (isCurrent && implicitHeight > 0)
                                titleCarousel.activeHeight = implicitHeight
                        }

                        // One line each; text too long to fit glides sideways between soft edges.
                        readonly property bool marqueeActive: root.open && isCurrent

                        MarqueeLabel {
                            Layout.fillWidth: true
                            running: titleSlide.marqueeActive
                            fadeWidth: root.wide ? 32 : 26
                            gap: root.wide ? 72 : 56
                            text: titleSlide.info
                                ? titleSlide.info.title
                                : (titleSlide.isCurrent ? qsTr("Nothing playing") : "")
                            color: root.theme.textPrimary
                            font.pixelSize: root.wide ? 28 : 22
                            font.weight: Font.Bold
                        }

                        MarqueeLabel {
                            Layout.fillWidth: true
                            Layout.topMargin: 6
                            running: titleSlide.marqueeActive
                            fadeWidth: 22
                            text: titleSlide.info
                                ? titleSlide.info.artist
                                : (titleSlide.isCurrent ? qsTr("Pick a song and let it glow.") : "")
                            color: titleSlide.info ? root.theme.textSecondary : root.theme.textMuted
                            font.pixelSize: root.wide ? 17 : 15
                            font.weight: Font.Medium
                        }

                        MarqueeLabel {
                            Layout.fillWidth: true
                            Layout.topMargin: 3
                            visible: titleSlide.info !== null
                                && titleSlide.info.album !== undefined
                                && titleSlide.info.album.length > 0
                            running: titleSlide.marqueeActive
                            fadeWidth: 20
                            gap: 48
                            text: titleSlide.info && titleSlide.info.album ? titleSlide.info.album : ""
                            color: root.theme.textMuted
                            font.pixelSize: 13
                        }
                    }
                }
            }

            // Waveform scrubber with timestamps
            WaveformScrubber {
                id: scrubber
                Layout.fillWidth: true
                Layout.topMargin: root.wide ? 32 : 24
                Layout.preferredHeight: 56
                theme: root.theme
                peaks: root.waveformPeaks
                positionSecs: root.player.positionSecs
                durationSecs: root.player.durationSecs
                interactive: root.player.hasTrack
                loading: root.player.waveformLoading
                compact: true
                // The opaque gray of the theme clashes with the cover-tinted backdrop
                unplayedColor: root.overlayTrackColor
                hoverColor: root.overlayHoverColor
                formatTimeFn: root.formatTimeFn
                onSeekRequested: function(targetSecs) {
                    root.player.seekTo(targetSecs)
                }
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: 4
                Layout.leftMargin: 4
                Layout.rightMargin: 4

                Label {
                    text: root.formatTimeFn(scrubber.displaySecs)
                    color: root.theme.textSecondary
                    font.pixelSize: 12
                    font.weight: Font.Medium
                    font.features: { "tnum": 1 }
                }

                Label {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    opacity: root.player.waveformLoading && root.player.hasTrack ? 1.0 : 0.0
                    Behavior on opacity { NumberAnimation { duration: 220 } }
                    text: root.player.trackLoading ? qsTr("Loading…") : qsTr("Analyzing waveform…")
                    color: root.theme.textMuted
                    font.pixelSize: 11
                    elide: Text.ElideRight
                }

                Label {
                    text: root.formatTimeFn(root.player.durationSecs)
                    color: root.theme.textMuted
                    font.pixelSize: 12
                    font.weight: Font.Medium
                    font.features: { "tnum": 1 }
                }
            }

            // Transport
            Row {
                Layout.alignment: Qt.AlignHCenter
                Layout.topMargin: root.wide ? 22 : 16
                spacing: root.wide ? 18 : 10

                IconButton {
                    anchors.verticalCenter: parent.verticalCenter
                    theme: root.theme
                    size: 44
                    iconSize: 19
                    icon: "shuffle"
                    active: root.player.shuffleMode !== "Off"
                    tooltip: qsTr("Shuffle: %1").arg(root.player.shuffleMode)
                    tooltipShortcut: "S"
                    onClicked: root.player.cycleShuffleMode()
                }

                IconButton {
                    anchors.verticalCenter: parent.verticalCenter
                    theme: root.theme
                    size: 52
                    iconSize: 24
                    icon: "previous"
                    enabled: root.player.canGoPrevious || root.player.hasTrack
                    tooltip: qsTr("Previous track")
                    tooltipShortcut: "Ctrl+Left"
                    onClicked: root.player.previousTrack()
                }

                IconButton {
                    anchors.verticalCenter: parent.verticalCenter
                    theme: root.theme
                    primary: true
                    size: 72
                    iconSize: 28
                    icon: root.player.playing ? "pause" : "play"
                    enabled: root.player.hasTrack
                    tooltip: root.player.playing ? qsTr("Pause") : qsTr("Play")
                    tooltipShortcut: "Space"
                    onClicked: root.player.togglePlayback()
                }

                IconButton {
                    anchors.verticalCenter: parent.verticalCenter
                    theme: root.theme
                    size: 52
                    iconSize: 24
                    icon: "next"
                    enabled: root.player.canGoNext
                    tooltip: qsTr("Next track")
                    tooltipShortcut: "Ctrl+Right"
                    onClicked: root.player.nextTrack()
                }

                IconButton {
                    anchors.verticalCenter: parent.verticalCenter
                    theme: root.theme
                    size: 44
                    iconSize: 19
                    icon: root.player.repeatMode === "One" ? "repeat-one" : "repeat"
                    active: root.player.repeatMode !== "Off"
                    tooltip: qsTr("Repeat: %1").arg(root.player.repeatMode)
                    tooltipShortcut: "R"
                    onClicked: root.player.cycleRepeatMode()
                }
            }

            // Volume
            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: root.wide ? 24 : 18
                spacing: 8

                VolumeControl {
                    id: volumeControl
                    Layout.fillWidth: true
                    // Ignore the implicit width so the stretched rail doesn't feed back into the layout
                    Layout.preferredWidth: 1
                    theme: root.theme
                    volume: root.player.volume
                    sliderWidth: Math.max(60, width - 38)
                    railColor: root.overlayTrackColor
                    onMuteToggled: root.muteToggled()
                    onVolumeMoved: function(value) { root.volumeMoved(value) }
                }

                Label {
                    Layout.preferredWidth: 36
                    horizontalAlignment: Text.AlignRight
                    text: Math.round(volumeControl.shownValue * 100) + "%"
                    color: root.theme.textMuted
                    font.pixelSize: 12
                    font.weight: Font.Medium
                    font.features: { "tnum": 1 }
                }
            }

            // Quick actions: speed · EQ · queue
            Row {
                Layout.alignment: Qt.AlignHCenter
                Layout.topMargin: root.wide ? 20 : 14
                spacing: 8

                IconButton {
                    id: speedButton
                    theme: root.theme
                    tonal: true
                    size: 34
                    iconSize: 15
                    icon: "gauge"
                    text: (Math.abs(root.player.playbackSpeed - Math.round(root.player.playbackSpeed)) < 0.001
                           ? root.player.playbackSpeed.toFixed(1)
                           : ("" + root.player.playbackSpeed)) + "×"
                    active: Math.abs(root.player.playbackSpeed - 1.0) > 0.01
                    tooltip: qsTr("Playback speed")
                    onClicked: speedMenu.popup(speedButton, 0, -210)

                    ActionMenu {
                        id: speedMenu
                        theme: root.theme
                        headerTitle: qsTr("Playback Speed")
                        items: (root.speedOptions || []).map(function(opt) {
                            return {
                                text: opt + "×",
                                checkable: true,
                                checked: Math.abs(opt - root.player.playbackSpeed) < 0.02,
                                triggered: function() { root.player.applyPlaybackSpeed(opt) }
                            }
                        })
                    }
                }

                IconButton {
                    theme: root.theme
                    tonal: true
                    size: 34
                    iconSize: 15
                    icon: "equalizer"
                    text: root.player.eqBypassed ? qsTr("EQ off") : root.player.activeEqPreset
                    tooltip: qsTr("Open equalizer")
                    onClicked: {
                        root.closeRequested()
                        root.openEqualizerRequested()
                    }
                }

                IconButton {
                    theme: root.theme
                    tonal: true
                    size: 34
                    iconSize: 15
                    icon: "queue"
                    text: root.player.queueCount > 0 ? qsTr("Queue · %1").arg(root.player.queueCount) : qsTr("Queue")
                    tooltip: qsTr("Open playback queue")
                    tooltipShortcut: "Q"
                    onClicked: {
                        root.closeRequested()
                        root.openQueueRequested()
                    }
                }
            }
        }
    }
}
