import QtQuick
import QtQuick.Controls
import QtQuick.Effects

// Album artwork with truly rounded corners and a playful gradient placeholder.
Item {
    id: root

    required property var theme
    property string source: ""
    property real radius: theme.radiusLg
    property int sourceSize: 512
    property int glyphSize: Math.max(14, Math.round(Math.min(width, height) * 0.34))

    // Crossfade length when `source` changes (0 = swap instantly, the default for list rows)
    property int fadeDuration: 0

    readonly property bool hasImage: img.hasImage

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

    CrossfadeImage {
        id: img
        anchors.fill: parent
        source: root.source
        sourceSize: root.sourceSize
        duration: root.fadeDuration
        mipmap: true
        visible: false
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
        source: img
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
