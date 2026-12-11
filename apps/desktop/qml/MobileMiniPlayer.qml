import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// Compact (mobile) mini player. The track row is a three-card carousel (previous, current,
// next) that follows the finger 1:1: let go past a third of the width, or flick, and the
// neighbour slides in at the finger's speed; otherwise it springs back. Where there is no
// neighbour the row rubber-bands. Dragging up pulls the full-screen player up with the finger.
Rectangle {
    id: root

    required property var player
    required property var theme
    property var queueState: ({})

    // Which way a left swipe goes. true (Apple Music / iOS): left = next, right = previous.
    property bool swipeLeftForNext: true

    // How far the full-screen player is pulled up from the window's bottom edge, in pixels.
    // Animates back to 0 on release, so the full player can follow it continuously.
    property real pullUpDistance: 0.0
    Behavior on pullUpDistance {
        enabled: !gestureMouse.pressed
        NumberAnimation { duration: 280; easing.type: Easing.OutCubic }
    }
    // Upward speed (px/s) of the last pull-up when the fingers let go, so the full player can
    // carry on rising at that speed.
    property real pullUpVelocity: 0.0

    signal expandRequested()

    implicitHeight: 68
    color: root.theme.bgNowPlaying
    clip: true

    readonly property real progressRatio: player.durationSecs > 0
        ? Math.max(0.0, Math.min(1.0, player.positionSecs / player.durationSecs))
        : 0.0

    // ── Track data for the three cards ──
    readonly property var currentInfo: player.hasTrack
        ? ({
            id: player.currentTrackId,
            title: player.currentTitle,
            artist: player.currentArtist,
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

    // Card i shows cardRoles[i] ("prev", "cur" or "next"). A committed swipe rotates the roles
    // instead of reloading data, so the card that slid in stays put with its artwork loaded.
    property var cardRoles: ["prev", "cur", "next"]
    property var cardInfos: [null, null, null]
    property bool settling: false

    // Horizontal offset of the whole carousel, in pixels.
    property real dragX: 0.0
    readonly property real cardGap: 24
    readonly property real pageWidth: pager.width + cardGap
    // Side (-1 left, +1 right) the next card waits on; the previous card waits opposite.
    readonly property int nextSide: swipeLeftForNext ? 1 : -1

    function infoFor(role) {
        if (role === "cur") return currentInfo
        if (role === "next") return nextInfo
        return previousInfo
    }

    function syncCards() {
        if (settling) return
        var infos = []
        for (var i = 0; i < cardRoles.length; i++)
            infos.push(infoFor(cardRoles[i]))
        cardInfos = infos
    }

    onCurrentInfoChanged: syncCards()
    onPreviousInfoChanged: syncCards()
    onNextInfoChanged: syncCards()
    Component.onCompleted: syncCards()

    function slotOf(role) {
        if (role === "cur") return 0
        return role === "next" ? nextSide : -nextSide
    }

    // iOS-style rubber band: gives less and less the further you pull.
    function rubberBand(offset, dimension) {
        var d = Math.max(1, dimension)
        var mag = (1.0 - 1.0 / (Math.abs(offset) * 0.55 / d + 1.0)) * d
        return offset < 0 ? -mag : mag
    }

    // Moving the carousel by `dx` heads towards the next track when it moves away from the
    // side the next card waits on.
    function directionFor(dx) {
        if (dx === 0) return ""
        return (dx < 0) === (nextSide > 0) ? "next" : "prev"
    }

    function canGo(direction) {
        return direction === "next" ? hasNext : direction === "prev" ? hasPrevious : false
    }

    // Animates the carousel to `target`, matching the finger's speed when it is moving that way.
    function settleTo(target, velocity, action) {
        var distance = Math.abs(target - dragX)
        var speed = Math.abs(velocity)
        var towards = (target - dragX) * velocity > 0
        // An OutCubic curve starts at 3x its average speed, so this hands off at finger speed.
        var ms = towards && speed > 1 ? 3000 * distance / speed : 320
        settleAnim.stop()
        settleAnim.pendingAction = action
        settleAnim.from = dragX
        settleAnim.to = target
        settleAnim.duration = Math.max(160, Math.min(360, ms))
        settling = true
        settleAnim.start()
    }

    function finishSettle() {
        var action = settleAnim.pendingAction
        settleAnim.pendingAction = ""
        if (action === "next" || action === "prev") {
            // Rotate roles so the card that slid in becomes the centre card where it already is.
            var other = action === "next" ? "prev" : "next"
            var roles = []
            for (var i = 0; i < cardRoles.length; i++) {
                var r = cardRoles[i]
                roles.push(r === action ? "cur" : r === "cur" ? other : action)
            }
            cardRoles = roles
            dragX = 0
            if (action === "next")
                player.nextTrack()
            else
                player.skipToPreviousTrack()
        }
        settling = false
        syncCards()
    }

    NumberAnimation {
        id: settleAnim
        target: root
        property: "dragX"
        easing.type: Easing.OutCubic
        property string pendingAction: ""
        onRunningChanged: if (!running && root.settling) root.finishSettle()
    }

    Accessible.role: Accessible.Pane
    Accessible.name: player.hasTrack
        ? (swipeLeftForNext
            ? qsTr("Mini player: %1 by %2. Tap or swipe up for full-screen player, swipe left for next track, swipe right for previous track.")
            : qsTr("Mini player: %1 by %2. Tap or swipe up for full-screen player, swipe left for previous track, swipe right for next track."))
            .arg(player.currentTitle)
            .arg(player.currentArtist)
        : qsTr("Mini player: no track loaded")

    // Top border hairline
    Rectangle {
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: 1
        color: root.theme.borderSubtle
    }

    // Thin live playback progress strip across top of mini-player
    Rectangle {
        anchors.top: parent.top
        anchors.left: parent.left
        width: parent.width * root.progressRatio
        height: 2.5
        color: root.theme.accentBright
    }

    // Subtle pull-up handle pill
    Rectangle {
        anchors.top: parent.top
        anchors.topMargin: 5
        anchors.horizontalCenter: parent.horizontalCenter
        width: 34
        height: 3.5
        radius: 2
        color: root.theme.borderStrong
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: 12
        anchors.rightMargin: 12
        anchors.topMargin: 8
        anchors.bottomMargin: 4
        spacing: 10

        // Gesture-enabled track carousel: tap or swipe up to expand, swipe sideways to skip.
        Item {
            id: pager
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true

            Accessible.role: Accessible.Button
            Accessible.name: qsTr("Open full-screen now playing view")
            Accessible.onPressAction: root.expandRequested()

            Repeater {
                model: 3

                delegate: Item {
                    id: card
                    required property int index
                    readonly property string role: root.cardRoles[index]
                    readonly property var info: root.cardInfos[index]
                    readonly property bool isCurrent: role === "cur"

                    width: pager.width
                    height: pager.height
                    x: root.slotOf(role) * root.pageWidth + root.dragX
                    // A side with no track shows nothing, so a rubber-band reveals empty space.
                    visible: x > -width && x < pager.width && (isCurrent || info !== null)
                    Accessible.ignored: !isCurrent

                    RowLayout {
                        anchors.fill: parent
                        spacing: 10

                        Rectangle {
                            Layout.preferredWidth: 44
                            Layout.preferredHeight: 44
                            radius: 6
                            color: root.theme.bgArtwork
                            clip: true

                            CrossfadeImage {
                                id: cardArt
                                anchors.fill: parent
                                source: card.info && card.info.artworkUrl ? card.info.artworkUrl : ""
                                sourceSize: 128
                                duration: 180
                            }

                            Label {
                                anchors.centerIn: parent
                                visible: !cardArt.hasImage
                                text: "♪"
                                color: root.theme.textMuted
                                font.pixelSize: 20
                                Accessible.ignored: true
                            }
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2

                            Label {
                                Layout.fillWidth: true
                                text: card.info ? card.info.title : ""
                                color: root.theme.textPrimary
                                font.pixelSize: 14
                                font.weight: Font.DemiBold
                                elide: Text.ElideRight
                            }

                            Label {
                                Layout.fillWidth: true
                                text: card.info
                                    ? card.info.artist
                                    : (card.isCurrent ? qsTr("Tap to open player") : "")
                                color: root.theme.textSecondary
                                font.pixelSize: 12
                                elide: Text.ElideRight
                            }
                        }
                    }
                }
            }

            MouseArea {
                id: gestureMouse
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                // Keep the touch once a swipe starts so an ancestor can't steal it.
                preventStealing: true

                property real startX: 0
                property real startY: 0
                property real baseX: 0
                property real bottomGap: 0
                property string axis: ""   // "", "x", "y" or "none" once the slop is passed
                property var samples: []

                function addSample(px, py) {
                    var now = Date.now()
                    var s = samples
                    s.push({ t: now, x: px, y: py })
                    while (s.length > 2 && now - s[0].t > 100)
                        s.shift()
                    samples = s
                }

                // Finger velocity over the last ~100 ms, in px/s.
                function velocity() {
                    if (samples.length < 2) return { x: 0, y: 0 }
                    var a = samples[0]
                    var b = samples[samples.length - 1]
                    var dt = (b.t - a.t) / 1000
                    if (dt <= 0) return { x: 0, y: 0 }
                    return { x: (b.x - a.x) / dt, y: (b.y - a.y) / dt }
                }

                function horizontalOffset(dx) {
                    var raw = baseX + dx
                    if (root.canGo(root.directionFor(raw)))
                        return Math.max(-root.pageWidth, Math.min(root.pageWidth, raw))
                    return root.rubberBand(raw, pager.width)
                }

                // The full player starts below the mini player, so close that gap over the
                // first stretch of the drag; after that it tracks the finger exactly.
                function pullFor(dy) {
                    var up = Math.max(0, -dy)
                    var t = Math.min(1, up / 80)
                    return up + bottomGap * (1 - (1 - t) * (1 - t))
                }

                onPressed: function(mouse) {
                    // Grabbing a settling carousel finishes it first, so the new drag starts clean.
                    if (settleAnim.running)
                        settleAnim.complete()
                    startX = mouse.x
                    startY = mouse.y
                    baseX = root.dragX
                    axis = ""
                    samples = []
                    addSample(mouse.x, mouse.y)
                    var top = root.mapToItem(null, 0, 0).y
                    bottomGap = Math.max(0, root.Window.height - top)
                }

                onPositionChanged: function(mouse) {
                    if (!pressed) return
                    addSample(mouse.x, mouse.y)
                    var dx = mouse.x - startX
                    var dy = mouse.y - startY

                    if (axis === "") {
                        var slop = (Qt.styleHints && Qt.styleHints.startDragDistance)
                            ? Qt.styleHints.startDragDistance
                            : 10
                        if (Math.abs(dx) < slop && Math.abs(dy) < slop) return
                        if (Math.abs(dx) >= Math.abs(dy)) axis = "x"
                        else axis = dy < 0 ? "y" : "none"
                        // Start from where the finger is now, not with a jump of `slop` pixels.
                        startX = mouse.x
                        startY = mouse.y
                        dx = 0
                        dy = 0
                    }

                    if (axis === "x")
                        root.dragX = horizontalOffset(dx)
                    else if (axis === "y")
                        root.pullUpDistance = pullFor(dy)
                }

                onReleased: function(mouse) {
                    addSample(mouse.x, mouse.y)
                    var v = velocity()
                    root.pullUpVelocity = axis === "y" ? Math.max(0, -v.y) : 0

                    if (axis === "") {
                        root.expandRequested()
                    } else if (axis === "x") {
                        root.dragX = horizontalOffset(mouse.x - startX)
                        var offset = root.dragX
                        var dir = root.directionFor(offset)
                        var flung = Math.abs(v.x) > 350 && v.x * offset > 0
                        if (root.canGo(dir) && (Math.abs(offset) > pager.width * 0.3 || flung)) {
                            var target = offset < 0 ? -root.pageWidth : root.pageWidth
                            root.settleTo(target, v.x, dir)
                        } else {
                            root.settleTo(0, v.x, "")
                        }
                    } else if (axis === "y") {
                        var up = startY - mouse.y
                        if (up > 90 || (v.y < -500 && up > 0)) {
                            root.expandRequested()
                        }
                    }

                    // Behavior animates this back down (cancel) or hands off to the full
                    // player's own slide (commit).
                    root.pullUpDistance = 0
                    axis = ""
                }

                onCanceled: {
                    if (axis === "x")
                        root.settleTo(0, 0, "")
                    root.pullUpDistance = 0
                    axis = ""
                }

                // Two-finger trackpad swipes arrive as horizontal scrolling, not drags. The
                // carousel follows them the same way and skips once past a third of the width.
                property real wheelRaw: 0
                property bool wheelLocked: false

                onWheel: function(wheel) {
                    var d = wheel.pixelDelta.x !== 0 ? wheel.pixelDelta.x : wheel.angleDelta.x / 4
                    var dy = wheel.pixelDelta.y !== 0 ? wheel.pixelDelta.y : wheel.angleDelta.y / 4
                    if (pressed) {
                        wheel.accepted = false
                        return
                    }
                    if (wheel.phase === Qt.ScrollBegin) {
                        wheelLocked = false
                        wheelRaw = 0
                    }
                    if (wheel.phase === Qt.ScrollEnd) {
                        wheelIdle.stop()
                        var wasLocked = wheelLocked
                        wheelLocked = false
                        wheelRaw = 0
                        if (!wasLocked && root.dragX !== 0)
                            root.settleTo(0, 0, "")
                        return
                    }
                    if (Math.abs(d) <= Math.abs(dy)) {
                        wheel.accepted = false
                        return
                    }
                    wheelIdle.restart()
                    // Ignore the momentum tail of a swipe that already skipped.
                    if (wheelLocked) return
                    if (wheelRaw === 0 && settleAnim.running)
                        settleAnim.complete()

                    // Move content directly with Qt wheel deltas (matching Flickable and native
                    // macOS natural scrolling): fingers left -> negative delta -> carousel moves
                    // left (next); fingers right -> positive delta -> carousel moves right (previous).
                    wheelRaw += d
                    baseX = 0
                    root.dragX = horizontalOffset(wheelRaw)

                    var dir = root.directionFor(root.dragX)
                    if (root.canGo(dir) && Math.abs(root.dragX) > pager.width * 0.3) {
                        wheelLocked = true
                        wheelRaw = 0
                        var target = root.dragX < 0 ? -root.pageWidth : root.pageWidth
                        root.settleTo(target, root.dragX < 0 ? -1500 : 1500, dir)
                    }
                }

                Timer {
                    id: wheelIdle
                    interval: 160
                    onTriggered: {
                        var wasLocked = gestureMouse.wheelLocked
                        gestureMouse.wheelLocked = false
                        gestureMouse.wheelRaw = 0
                        if (!wasLocked && root.dragX !== 0 && !gestureMouse.pressed)
                            root.settleTo(0, 0, "")
                    }
                }
            }
        }

        // Touch-friendly Play / Pause button (>= 44x44)
        Button {
            Layout.preferredWidth: 48
            Layout.preferredHeight: 44
            text: player.playing ? "❚❚" : "▶"
            highlighted: true
            enabled: player.hasTrack
            Accessible.role: Accessible.Button
            Accessible.name: player.playing
                ? qsTr("Pause %1").arg(player.currentTitle)
                : qsTr("Play %1").arg(player.currentTitle)
            onClicked: player.togglePlayback()
        }
    }
}
