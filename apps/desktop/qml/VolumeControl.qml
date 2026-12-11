import QtQuick
import QtQuick.Controls
import QtQuick.Effects

// Mute toggle plus a slim gradient volume slider with a glowing knob.
Row {
    id: root

    required property var theme
    required property real volume
    // Length of the slider rail; stretch it where there is room (full-screen player).
    property real sliderWidth: 104
    // Unfilled part of the rail; override over colorful backdrops.
    property color railColor: theme.waveformUnplayed

    signal volumeMoved(real value)
    signal muteToggled()

    property bool dragging: false
    property real dragValue: 0.0
    readonly property real shownValue: dragging ? dragValue : Math.max(0.0, Math.min(1.0, volume))

    spacing: 4

    IconButton {
        anchors.verticalCenter: parent.verticalCenter
        theme: root.theme
        icon: root.shownValue <= 0.001 ? "mute" : (root.shownValue < 0.5 ? "volume-low" : "volume")
        tooltip: root.shownValue <= 0.001 ? qsTr("Unmute") : qsTr("Mute")
        tooltipShortcut: "M"
        onClicked: root.muteToggled()
    }

    Item {
        id: track
        anchors.verticalCenter: parent.verticalCenter
        width: root.sliderWidth
        height: 24
        activeFocusOnTab: true

        Accessible.role: Accessible.Slider
        Accessible.name: qsTr("Volume, %1 percent").arg(Math.round(root.shownValue * 100))

        Keys.onLeftPressed: root.volumeMoved(Math.max(0.0, root.volume - 0.05))
        Keys.onRightPressed: root.volumeMoved(Math.min(1.0, root.volume + 0.05))

        readonly property bool hot: sliderMouse.containsMouse || root.dragging || activeFocus

        Rectangle {
            id: rail
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width
            height: 4
            radius: 2
            color: root.railColor

            Rectangle {
                width: Math.max(height, parent.width * root.shownValue)
                height: parent.height
                radius: parent.radius
                visible: root.shownValue > 0.001
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0.0; color: root.theme.accent }
                    GradientStop { position: 1.0; color: root.theme.accentAlt }
                }
            }
        }

        Rectangle {
            id: knob
            width: 12
            height: 12
            radius: 6
            anchors.verticalCenter: parent.verticalCenter
            x: Math.max(0, Math.min(track.width - width, track.width * root.shownValue - width / 2))
            color: "#FFFFFF"
            scale: track.hot ? 1.0 : 0.0
            Behavior on scale { NumberAnimation { duration: 180; easing.type: Easing.OutBack } }

            layer.enabled: track.hot
            layer.effect: MultiEffect {
                shadowEnabled: true
                shadowColor: root.theme.accentGlow
                shadowBlur: 0.7
                blurMax: 16
                autoPaddingEnabled: true
            }
        }

        MouseArea {
            id: sliderMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor

            function valueAt(mx) {
                return Math.max(0.0, Math.min(1.0, mx / width))
            }

            onPressed: function(mouse) {
                track.forceActiveFocus()
                root.dragging = true
                root.dragValue = valueAt(mouse.x)
                root.volumeMoved(root.dragValue)
            }
            onPositionChanged: function(mouse) {
                if (!pressed)
                    return
                root.dragValue = valueAt(mouse.x)
                root.volumeMoved(root.dragValue)
            }
            onReleased: root.dragging = false
            onCanceled: root.dragging = false
            onWheel: function(wheel) {
                var delta = wheel.angleDelta.y !== 0 ? wheel.angleDelta.y : wheel.angleDelta.x
                root.volumeMoved(Math.max(0.0, Math.min(1.0, root.volume + (delta > 0 ? 0.05 : -0.05))))
            }
        }
    }
}
