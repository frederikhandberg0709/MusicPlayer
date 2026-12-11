import QtQuick
import QtQuick.Controls
import QtQuick.Effects

// Album artwork with truly rounded corners and a playful gradient placeholder.
// Uses a single lightweight Image when fadeDuration === 0 (list rows) and
// CrossfadeImage only when crossfading (now-playing / full-screen art).
Item {
    id: root

    required property var theme
    property string source: ""
    property real radius: theme.radiusLg
    property int sourceSize: 512
    property int glyphSize: Math.max(14, Math.round(Math.min(width, height) * 0.34))

    // Crossfade length when `source` changes (0 = swap instantly, the default for list rows)
    property int fadeDuration: 0
    // Always use the crossfading image, so a source change keeps showing the old picture until
    // the new one has loaded (the fast path blanks to the placeholder meanwhile).
    property bool crossfade: false
    // Latch crossfade mode once enabled so temporary `fadeDuration: 0` (e.g. during swipe
    // settle in FullScreenPlayer) swaps immediately without destroying CrossfadeImage.
    property bool _everCrossfaded: false
    readonly property bool useCrossfade: crossfade || _everCrossfaded || fadeDuration > 0

    onFadeDurationChanged: if (fadeDuration > 0) _everCrossfaded = true
    Component.onCompleted: if (fadeDuration > 0) _everCrossfaded = true
    readonly property bool hasImage: useCrossfade
        ? (crossfadeLoader.item ? crossfadeLoader.item.hasImage : false)
        : (staticImg.source.toString().length > 0 && staticImg.status === Image.Ready)

    Accessible.ignored: true

    // Placeholder: soft accent gradient with a note glyph
    Rectangle {
        anchors.fill: parent
        radius: root.radius
        opacity: root.hasImage ? 0.0 : 1.0
        Behavior on opacity {
            enabled: root.fadeDuration > 0
            NumberAnimation { duration: root.fadeDuration; easing.type: Easing.InOutQuad }
        }
        gradient: Gradient {
            orientation: Gradient.Vertical
            GradientStop { position: 0.0; color: Qt.tint(root.theme.bgArtwork, Qt.rgba(0.55, 0.36, 0.96, 0.22)) }
            GradientStop { position: 1.0; color: Qt.tint(root.theme.bgArtwork, Qt.rgba(0.93, 0.28, 0.60, 0.16)) }
        }

        Glyph {
            anchors.centerIn: parent
            width: root.glyphSize
            height: root.glyphSize
            name: "music"
            color: root.theme.textMuted
            strokeWidth: 1.6
        }
    }

    Item {
        id: imgContainer
        anchors.fill: parent
        visible: false

        // Fast path for list rows (fadeDuration === 0): single async Image
        Image {
            id: staticImg
            anchors.fill: parent
            visible: !root.useCrossfade
            source: root.useCrossfade ? "" : root.source
            sourceSize.width: root.sourceSize
            sourceSize.height: root.sourceSize
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            cache: true
            smooth: true
            mipmap: false
        }

        // Crossfade path for hero/now-playing artwork (fadeDuration > 0)
        Loader {
            id: crossfadeLoader
            anchors.fill: parent
            active: root.useCrossfade
            visible: root.useCrossfade
            sourceComponent: CrossfadeImage {
                source: root.source
                sourceSize: root.sourceSize
                duration: root.fadeDuration
                mipmap: false
            }
        }
    }

    Rectangle {
        id: mask
        anchors.fill: parent
        radius: root.radius
        visible: false
        layer.enabled: true
        layer.smooth: true
    }

    MultiEffect {
        anchors.fill: parent
        source: imgContainer
        visible: root.hasImage
        maskEnabled: true
        maskSource: mask
        maskThresholdMin: 0.5
        maskSpreadAtMin: 1.0
    }

    // Hairline so art never bleeds into the background
    Rectangle {
        anchors.fill: parent
        radius: root.radius
        color: "transparent"
        border.color: root.theme.borderGlass
        border.width: 1
    }
}
