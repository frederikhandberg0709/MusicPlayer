import QtQuick
import QtQuick.Controls
import QtQuick.Effects

// One-line label that, when its text is wider than the space it has, rests for a moment and
// then glides its text sideways in a seamless loop (a second copy follows the first), with
// soft feathered edges instead of a hard clip or an ellipsis. Text that fits sits still and
// aligned like a plain Label.
Item {
    id: root

    property string text: ""
    property color color: "white"
    property alias font: label.font
    property int horizontalAlignment: Text.AlignHCenter
    // Scroll only while this is true (e.g. the label belongs to the track on screen).
    property bool running: true
    // Width of each feathered edge.
    property real fadeWidth: 24
    // Space between the end of the text and the start of its repeat.
    property real gap: 56
    // Average glide speed in px/s, and the rest before each pass.
    property real speed: 34
    property int restDuration: 2600

    readonly property bool overflowing: width > 0 && label.implicitWidth > width + 0.5
    readonly property real distance: label.implicitWidth + gap
    property real offset: 0
    // The leading edge only feathers while the text is away from its start, so a label at
    // rest begins crisply; it eases in and out as the glide leaves and returns.
    readonly property real leadingFade: Math.max(0, Math.min(1, -offset / fadeWidth,
                                                            (distance + offset) / fadeWidth))
    readonly property bool shouldRun: running && overflowing && visible

    implicitWidth: label.implicitWidth
    implicitHeight: label.implicitHeight

    Accessible.role: Accessible.StaticText
    Accessible.name: text

    function restart() {
        glide.stop()
        offset = 0
        if (shouldRun)
            glide.start()
    }

    onShouldRunChanged: Qt.callLater(restart)
    onDistanceChanged: Qt.callLater(restart)
    onTextChanged: Qt.callLater(restart)

    SequentialAnimation {
        id: glide
        loops: Animation.Infinite

        PauseAnimation { duration: root.restDuration }
        // Ends where the repeat has taken the original's place, so the loop has no seam.
        NumberAnimation {
            target: root
            property: "offset"
            from: 0
            to: -root.distance
            duration: Math.max(1, root.distance / root.speed * 1000)
            easing.type: Easing.InOutSine
        }
    }

    Item {
        id: viewport
        anchors.fill: parent
        clip: root.overflowing

        layer.enabled: root.overflowing
        layer.effect: MultiEffect {
            maskEnabled: true
            maskSource: fadeMask
            // Turns the linear mask ramp into a smoothstep ease (defaults give a hard edge).
            maskThresholdMin: 0.5
            maskSpreadAtMin: 1.0
        }

        Label {
            id: label
            x: root.overflowing
               ? root.offset
               : root.horizontalAlignment === Text.AlignLeft
                 ? 0
                 : root.horizontalAlignment === Text.AlignRight
                   ? Math.round(root.width - implicitWidth)
                   : Math.round((root.width - implicitWidth) / 2)
            anchors.verticalCenter: parent.verticalCenter
            text: root.text
            color: root.color
            textFormat: Text.PlainText
            wrapMode: Text.NoWrap
            maximumLineCount: 1
            Accessible.ignored: true
        }

        Label {
            visible: root.overflowing
            x: label.x + root.distance
            anchors.verticalCenter: parent.verticalCenter
            text: root.text
            color: root.color
            font: label.font
            textFormat: Text.PlainText
            wrapMode: Text.NoWrap
            maximumLineCount: 1
            Accessible.ignored: true
        }
    }

    // Alpha ramp for the feathered edges: opaque in the middle, clear at each side.
    Rectangle {
        id: fadeMask
        width: root.width
        height: root.height
        visible: false
        layer.enabled: true
        readonly property real edge: Math.min(0.45, root.fadeWidth / Math.max(1, width))
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0.0; color: Qt.rgba(1, 1, 1, 1 - root.leadingFade) }
            GradientStop { position: fadeMask.edge; color: "white" }
            GradientStop { position: 1 - fadeMask.edge; color: "white" }
            GradientStop { position: 1.0; color: "transparent" }
        }
    }
}
