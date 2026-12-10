import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtQuick.Layouts

// Sidebar hero: big artwork that glows in its own colors, with track labels below.
ColumnLayout {
    id: root

    required property var player
    required property var theme

    signal expandRequested()

    spacing: 0

    readonly property string artUrl: player.currentArtworkUrl || ""

    Accessible.role: Accessible.Pane
    Accessible.name: player.hasTrack
                     ? qsTr("Now playing: %1 by %2").arg(player.currentTitle).arg(player.currentArtist)
                     : qsTr("Nothing playing")

    Item {
        id: artArea
        Layout.fillWidth: true
        Layout.preferredHeight: width

        // Glow: a blurred copy of the artwork (or the accent gradient) bleeding out behind the art
        Item {
            id: glowSource
            anchors.fill: parent
            visible: false

            Image {
                id: glowImage
                anchors.fill: parent
                source: root.artUrl
                sourceSize.width: 96
                sourceSize.height: 96
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
                visible: root.artUrl.length > 0 && status === Image.Ready
            }

            Rectangle {
                anchors.fill: parent
                // Note: check status, not glowImage.visible — the parent is hidden, so visible is always false.
                visible: !(root.artUrl.length > 0 && glowImage.status === Image.Ready)
                radius: root.theme.radiusLg
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0.0; color: root.theme.accent }
                    GradientStop { position: 1.0; color: root.theme.accentAlt }
                }
            }
        }

        MultiEffect {
            anchors.fill: parent
            anchors.margins: -2
            anchors.topMargin: 16
            anchors.bottomMargin: -16
            brightness: 0.12
            source: glowSource
            autoPaddingEnabled: true
            blurEnabled: true
            blur: 1.0
            blurMax: 64
            saturation: 0.5
            opacity: root.player.hasTrack ? (root.player.playing ? 0.85 : 0.6) : 0.35
            Behavior on opacity { NumberAnimation { duration: 600; easing.type: Easing.OutCubic } }
        }

        ArtworkImage {
            id: art
            anchors.fill: parent
            theme: root.theme
            source: root.artUrl
            radius: root.theme.radiusLg
            sourceSize: 640
            scale: artMouse.pressed ? 0.97 : (artMouse.containsMouse && root.player.hasTrack ? 1.015 : 1.0)
            Behavior on scale { NumberAnimation { duration: 200; easing.type: Easing.OutBack } }
        }

        // Hover hint: expand to full-screen player
        Rectangle {
            anchors.right: art.right
            anchors.bottom: art.bottom
            anchors.margins: 10
            width: 30
            height: 30
            radius: 15
            color: "#99000000"
            opacity: artMouse.containsMouse && root.player.hasTrack ? 1.0 : 0.0
            Behavior on opacity { NumberAnimation { duration: 160 } }

            Glyph {
                anchors.centerIn: parent
                width: 14
                height: 14
                name: "expand"
                color: "#FFFFFF"
            }
        }

        MouseArea {
            id: artMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: root.player.hasTrack ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: if (root.player.hasTrack) root.expandRequested()
        }
    }

    // "Now playing" eyebrow with bouncing bars
    RowLayout {
        Layout.fillWidth: true
        Layout.topMargin: 16
        spacing: 6
        visible: root.player.hasTrack

        EqBars {
            Layout.preferredWidth: 11
            Layout.preferredHeight: 9
            color: root.theme.accentBright
            running: root.player.playing
        }

        Label {
            text: root.player.playing ? qsTr("NOW PLAYING") : qsTr("PAUSED")
            color: root.theme.accentBright
            font.pixelSize: 10
            font.weight: Font.Bold
            font.letterSpacing: 1.2
        }
    }

    Label {
        Layout.fillWidth: true
        Layout.topMargin: root.player.hasTrack ? 6 : 16
        text: root.player.hasTrack ? root.player.currentTitle : qsTr("Nothing playing")
        color: root.theme.textPrimary
        font.pixelSize: 17
        font.weight: Font.Bold
        wrapMode: Text.Wrap
        maximumLineCount: 2
        elide: Text.ElideRight
    }

    Label {
        Layout.fillWidth: true
        Layout.topMargin: 3
        text: root.player.hasTrack ? root.player.currentArtist : qsTr("Pick a song and let it glow.")
        color: root.player.hasTrack ? root.theme.textSecondary : root.theme.textMuted
        font.pixelSize: 13
        font.weight: Font.Medium
        elide: Text.ElideRight
    }

    Label {
        Layout.fillWidth: true
        Layout.topMargin: 2
        visible: root.player.hasTrack && root.player.currentAlbum.length > 0
        text: root.player.currentAlbum
        color: root.theme.textMuted
        font.pixelSize: 12
        elide: Text.ElideRight
    }
}
