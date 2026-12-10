import QtQuick
import QtQuick.Controls

Item {
    id: root

    required property var theme
    property string icon: ""
    property string label: ""
    property bool selected: false

    signal clicked()

    readonly property bool hovered: mouse.containsMouse

    implicitHeight: 38
    implicitWidth: 180
    activeFocusOnTab: true

    Accessible.role: Accessible.PageTab
    Accessible.name: label
    Accessible.checked: selected
    Accessible.onPressAction: root.clicked()
    Keys.onSpacePressed: root.clicked()
    Keys.onReturnPressed: root.clicked()

    Rectangle {
        anchors.fill: parent
        radius: root.theme.radiusMd
        color: root.selected ? root.theme.navSelected : (root.hovered ? root.theme.bgHover : "transparent")
        border.color: root.activeFocus ? root.theme.focusRing : "transparent"
        border.width: root.activeFocus ? 2 : 0
        Behavior on color { ColorAnimation { duration: 140 } }
    }

    // Glowing pill marking the selected item
    Rectangle {
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        width: 3
        height: root.selected ? 18 : 0
        radius: 1.5
        gradient: Gradient {
            GradientStop { position: 0.0; color: root.theme.accent }
            GradientStop { position: 1.0; color: root.theme.accentAlt }
        }
        Behavior on height { NumberAnimation { duration: 220; easing.type: Easing.OutBack } }
    }

    Row {
        anchors.verticalCenter: parent.verticalCenter
        anchors.left: parent.left
        anchors.leftMargin: 14
        spacing: 12

        Glyph {
            anchors.verticalCenter: parent.verticalCenter
            width: 17
            height: 17
            name: root.icon
            color: root.selected ? root.theme.accentBright : (root.hovered ? root.theme.textPrimary : root.theme.textSecondary)
        }

        Label {
            anchors.verticalCenter: parent.verticalCenter
            text: root.label
            color: root.selected || root.hovered ? root.theme.textPrimary : root.theme.textSecondary
            font.pixelSize: 13
            font.weight: root.selected ? Font.DemiBold : Font.Medium
        }
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.clicked()
    }
}
