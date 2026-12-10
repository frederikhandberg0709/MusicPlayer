import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtQuick.Layouts

// Sidebar hero: big artwork that glows in its own colors, with track labels below.
ColumnLayout {
    id: root

    required property var player
    required property var theme

    // User "Artwork glow" setting, 0 (off) .. 1. 0.6 is the default look.
    property real glowStrength: 0.6
    readonly property real glowGain: glowStrength / 0.6
    // User "Hover glow" setting, 0 (off) .. 1 (really bright): how much the glow swells on hover.
    property real glowHoverStrength: 0.7

    // 0..1, animated: how far into the hover state we are right now
    property real hoverLevel: glowStrength > 0.001 && artMouse.containsMouse ? 1.0 : 0.0
    Behavior on hoverLevel { NumberAnimation { duration: 380; easing.type: Easing.OutCubic } }
    // Effective boost = animation progress x user strength
    readonly property real hoverBoost: hoverLevel * glowHoverStrength

    // Base glow level for the playback state, animated so play/pause fades smoothly
    property real stateLevel: player.hasTrack ? (player.playing ? 0.9 : 0.65) : 0.45
    Behavior on stateLevel { NumberAnimation { duration: 600; easing.type: Easing.OutCubic } }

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

        readonly property bool glowHasArt: glowImage.hasImage

        // Glow: a blurred copy of the artwork (or the accent gradient) bleeding out behind the art.
        // Switch layers with opacity, never `visible`: toggling visibility of children inside this
        // hidden effect source does not reliably refresh the MultiEffect, so the glow vanished
        // once a song started playing.
        Item {
            id: glowSource
            anchors.fill: parent
            visible: false

            // Crossfades between songs so the halo melts from one cover's colors to the next.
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
                opacity: artArea.glowHasArt ? 0.0 : 1.0
                Behavior on opacity { NumberAnimation { duration: 700; easing.type: Easing.InOutQuad } }
                radius: root.theme.radiusLg
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0.0; color: root.theme.accent }
                    GradientStop { position: 1.0; color: root.theme.accentAlt }
                }
            }
        }

        // Larger than the art (and pushed down a bit) so the colored halo actually spills out around it.
        // Base halo. Hovering the cover spreads it wider and brightens it.
        MultiEffect {
            anchors.fill: parent
            anchors.leftMargin: -14 - 12 * root.hoverBoost
            anchors.rightMargin: -14 - 12 * root.hoverBoost
            anchors.topMargin: 4 - 12 * root.hoverBoost
            anchors.bottomMargin: -26 - 2 * root.hoverBoost
            source: glowSource
            visible: root.glowStrength > 0.001
            autoPaddingEnabled: true
            blurEnabled: true
            blur: 1.0
            blurMax: 64
            blurMultiplier: 1.0 + root.glowStrength + 0.5 * root.hoverBoost
            saturation: 0.7 + 0.4 * root.hoverBoost
            brightness: 0.18 * Math.min(1.6, root.glowGain) + 0.3 * root.hoverBoost
            opacity: Math.min(1.0, root.glowGain * root.stateLevel + root.hoverBoost)
        }

        // Hover-only intensifier: a second, tighter and much brighter halo stacked on top,
        // so a high "Hover glow" setting goes well past what one layer can reach.
        MultiEffect {
            anchors.fill: parent
            anchors.margins: -6 - 10 * root.hoverBoost
            anchors.topMargin: -2 - 8 * root.hoverBoost
            // Kept tight at the bottom so the bright halo doesn't wash out the labels below
            anchors.bottomMargin: -2
            source: glowSource
            visible: root.hoverBoost > 0.01
            autoPaddingEnabled: true
            blurEnabled: true
            blur: 1.0
            blurMax: 48
            blurMultiplier: 1.2
            saturation: 1.0
            brightness: 0.55 * root.hoverBoost
            opacity: Math.min(1.0, 1.1 * root.hoverBoost)
        }

        ArtworkImage {
            id: art
            anchors.fill: parent
            theme: root.theme
            source: root.artUrl
            radius: root.theme.radiusLg
            sourceSize: 640
            fadeDuration: 500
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
