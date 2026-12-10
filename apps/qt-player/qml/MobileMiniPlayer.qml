import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: root

    required property var player
    required property var theme

    signal expandRequested()

    implicitHeight: 68
    color: root.theme.bgNowPlaying
    clip: true

    property real swipeOffsetX: 0.0
    property real swipeOffsetY: 0.0
    property string swipeHint: ""
    readonly property real skipThreshold: 56.0
    readonly property real pullUpThreshold: 40.0

    readonly property real progressRatio: player.durationSecs > 0
        ? Math.max(0.0, Math.min(1.0, player.positionSecs / player.durationSecs))
        : 0.0

    Accessible.role: Accessible.Pane
    Accessible.name: player.hasTrack
        ? qsTr("Mini player: %1 by %2. Tap or swipe up for full-screen player, swipe left for next track, swipe right for previous track.")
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

    // Directional swipe feedback cue behind the sliding row
    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: 16
        anchors.rightMargin: 16
        visible: Math.abs(root.swipeOffsetX) > 12

        Label {
            visible: root.swipeOffsetX > 12
            text: qsTr("⏮ Previous")
            color: root.theme.accentBright
            font.pixelSize: 12
            font.weight: Font.DemiBold
            opacity: Math.min(1.0, root.swipeOffsetX / root.skipThreshold)
        }

        Item { Layout.fillWidth: true }

        Label {
            visible: root.swipeOffsetX < -12
            text: qsTr("Next ⏭")
            color: root.theme.accentBright
            font.pixelSize: 12
            font.weight: Font.DemiBold
            opacity: Math.min(1.0, -root.swipeOffsetX / root.skipThreshold)
        }
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: 12
        anchors.rightMargin: 8
        anchors.topMargin: 8
        anchors.bottomMargin: 4
        spacing: 10

        // Gesture-enabled track body (swipe left/right to skip, swipe up or tap to expand)
        Item {
            id: gestureZone
            Layout.fillWidth: true
            Layout.fillHeight: true

            RowLayout {
                id: trackInfoRow
                anchors.fill: parent
                spacing: 10
                x: root.swipeOffsetX

                Behavior on x {
                    enabled: !gestureMouse.pressed
                    NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                }

                Rectangle {
                    Layout.preferredWidth: 44
                    Layout.preferredHeight: 44
                    radius: 6
                    color: root.theme.bgArtwork
                    clip: true

                    Image {
                        anchors.fill: parent
                        source: player.currentArtworkUrl || ""
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                        cache: true
                        visible: status === Image.Ready
                    }

                    Label {
                        anchors.centerIn: parent
                        visible: !player.currentArtworkUrl || player.currentArtworkUrl.length === 0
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
                        text: root.swipeHint.length > 0 ? root.swipeHint : player.currentTitle
                        color: root.swipeHint.length > 0 ? root.theme.accentBright : root.theme.textPrimary
                        font.pixelSize: 14
                        font.weight: Font.DemiBold
                        elide: Text.ElideRight
                    }

                    Label {
                        Layout.fillWidth: true
                        text: player.hasTrack
                            ? player.currentArtist
                            : qsTr("Tap to open player")
                        color: root.theme.textSecondary
                        font.pixelSize: 12
                        elide: Text.ElideRight
                    }
                }
            }

            MouseArea {
                id: gestureMouse
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor

                property real startX: 0
                property real startY: 0
                property bool dragged: false

                onPressed: function(mouse) {
                    startX = mouse.x
                    startY = mouse.y
                    dragged = false
                    root.swipeOffsetX = 0
                    root.swipeOffsetY = 0
                    root.swipeHint = ""
                }

                onPositionChanged: function(mouse) {
                    if (!pressed) return
                    var dx = mouse.x - startX
                    var dy = mouse.y - startY

                    if (!dragged && (Math.abs(dx) > 8 || Math.abs(dy) > 8)) {
                        dragged = true
                    }

                    if (Math.abs(dx) >= Math.abs(dy)) {
                        root.swipeOffsetX = Math.max(-110, Math.min(110, dx))
                        root.swipeOffsetY = 0
                        if (dx < -root.skipThreshold && player.canGoNext) {
                            root.swipeHint = qsTr("Release for Next Track")
                        } else if (dx > root.skipThreshold && (player.canGoPrevious || player.hasTrack)) {
                            root.swipeHint = qsTr("Release for Previous Track")
                        } else {
                            root.swipeHint = ""
                        }
                    } else if (dy < 0) {
                        root.swipeOffsetX = 0
                        root.swipeOffsetY = dy
                        if (dy < -root.pullUpThreshold) {
                            root.swipeHint = qsTr("Release to Open Full Player")
                        } else {
                            root.swipeHint = ""
                        }
                    }
                }

                onReleased: function(mouse) {
                    var dx = mouse.x - startX
                    var dy = mouse.y - startY

                    if (!dragged) {
                        root.expandRequested()
                    } else if (Math.abs(dx) >= Math.abs(dy)) {
                        if (dx < -root.skipThreshold && player.canGoNext) {
                            player.nextTrack()
                        } else if (dx > root.skipThreshold && (player.canGoPrevious || player.hasTrack)) {
                            player.previousTrack()
                        }
                    } else if (dy < -root.pullUpThreshold) {
                        root.expandRequested()
                    }

                    root.swipeOffsetX = 0
                    root.swipeOffsetY = 0
                    root.swipeHint = ""
                }

                onCanceled: {
                    root.swipeOffsetX = 0
                    root.swipeOffsetY = 0
                    root.swipeHint = ""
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

        // Explicit accessible expand button for VoiceOver / TalkBack & keyboard users
        ToolButton {
            Layout.preferredWidth: 40
            Layout.preferredHeight: 44
            text: "▲"
            PillToolTip {
                theme: root.theme
                hovered: parent.hovered
                pressed: parent.pressed
                text: qsTr("Open Full-Screen Player")
            }
            Accessible.role: Accessible.Button
            Accessible.name: qsTr("Open full-screen now playing view")
            onClicked: root.expandRequested()
        }
    }
}
