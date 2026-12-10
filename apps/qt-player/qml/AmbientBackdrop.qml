import QtQuick
import QtQuick.Effects

// Window-wide ambient glow: the current artwork, heavily blurred and faded into the
// window background. Falls back to drifting violet/pink accent blobs.
Item {
    id: root

    required property var theme
    property string artworkUrl: ""
    property bool playing: false
    // User "Blur & glow" setting, 0 (off) .. 1. 0.6 is the default look.
    property real strength: 0.6
    readonly property real gain: strength / 0.6

    readonly property bool hasArt: artworkUrl.length > 0 && artImage.status === Image.Ready

    Accessible.ignored: true

    Rectangle {
        anchors.fill: parent
        color: root.theme.bgWindow
    }

    Item {
        id: glowSource
        anchors.fill: parent
        visible: false

        Image {
            id: artImage
            anchors.fill: parent
            source: root.artworkUrl
            // Tiny source: the blur makes detail irrelevant and keeps this cheap.
            sourceSize.width: 48
            sourceSize.height: 48
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            smooth: true
            opacity: root.hasArt ? 1.0 : 0.0
            Behavior on opacity { NumberAnimation { duration: 700; easing.type: Easing.OutCubic } }
        }

        // Default aurora when nothing is playing
        Item {
            anchors.fill: parent
            opacity: root.hasArt ? 0.0 : 1.0
            Behavior on opacity { NumberAnimation { duration: 700; easing.type: Easing.OutCubic } }

            Rectangle {
                id: blobA
                width: parent.width * 0.55
                height: width
                radius: width / 2
                color: root.theme.accent
                x: parent.width * 0.05
                y: -height * 0.45
                SequentialAnimation on x {
                    loops: Animation.Infinite
                    running: root.visible
                    NumberAnimation { to: root.width * 0.22; duration: 14000; easing.type: Easing.InOutSine }
                    NumberAnimation { to: root.width * 0.05; duration: 14000; easing.type: Easing.InOutSine }
                }
            }

            Rectangle {
                width: parent.width * 0.45
                height: width
                radius: width / 2
                color: root.theme.accentAlt
                x: parent.width * 0.55
                y: -height * 0.55
                SequentialAnimation on x {
                    loops: Animation.Infinite
                    running: root.visible
                    NumberAnimation { to: root.width * 0.38; duration: 17000; easing.type: Easing.InOutSine }
                    NumberAnimation { to: root.width * 0.55; duration: 17000; easing.type: Easing.InOutSine }
                }
            }
        }
    }

    MultiEffect {
        anchors.fill: parent
        source: glowSource
        visible: root.strength > 0.001
        blurEnabled: true
        blur: 1.0
        blurMax: 64
        blurMultiplier: 1.0 + root.strength
        saturation: 0.25
        opacity: Math.min(1.0, root.theme.backdropOpacity * root.gain * (root.hasArt ? (root.playing ? 1.0 : 0.75) : 0.7))
        Behavior on opacity { NumberAnimation { duration: 700; easing.type: Easing.OutCubic } }
    }

    // Fade so the bottom half settles back into the plain window color (keeps text readable)
    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            GradientStop { position: 0.0; color: Qt.rgba(root.theme.bgWindow.r, root.theme.bgWindow.g, root.theme.bgWindow.b, 0.0) }
            GradientStop { position: 0.55; color: Qt.rgba(root.theme.bgWindow.r, root.theme.bgWindow.g, root.theme.bgWindow.b, 0.75) }
            GradientStop { position: 1.0; color: root.theme.bgWindow }
        }
    }
}
