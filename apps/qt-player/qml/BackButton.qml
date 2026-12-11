import QtQuick
import QtQuick.Controls

// Pill "‹ Label" button for returning from a sub-page (Settings → Equalizer,
// Playlists → playlist).
Rectangle {
    id: root

    required property var theme
    property string text: ""

    signal clicked()

    implicitWidth: backRow.implicitWidth + 20
    implicitHeight: 32
    radius: height / 2
    color: backMouse.pressed ? theme.bgPressed : (backMouse.containsMouse ? theme.bgHover : theme.bgChip)
    border.color: activeFocus ? theme.focusRing : theme.borderGlass
    border.width: activeFocus ? 2 : 1
    activeFocusOnTab: true
    scale: backMouse.pressed ? 0.96 : 1
    Behavior on color { ColorAnimation { duration: 120 } }
    Behavior on scale { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }

    Accessible.role: Accessible.Button
    Accessible.name: qsTr("Back to %1").arg(root.text)
    Accessible.onPressAction: root.clicked()
    Keys.onSpacePressed: root.clicked()
    Keys.onReturnPressed: root.clicked()

    Row {
        id: backRow
        anchors.centerIn: parent
        spacing: 4

        Glyph {
            anchors.verticalCenter: parent.verticalCenter
            width: 16
            height: 16
            name: "chevron-left"
            color: backMouse.containsMouse ? root.theme.textPrimary : root.theme.textSecondary
        }

        Label {
            anchors.verticalCenter: parent.verticalCenter
            text: root.text
            color: backMouse.containsMouse ? root.theme.textPrimary : root.theme.textSecondary
            font.pixelSize: 13
            font.weight: Font.Medium
        }
    }

    MouseArea {
        id: backMouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.clicked()
    }
}
