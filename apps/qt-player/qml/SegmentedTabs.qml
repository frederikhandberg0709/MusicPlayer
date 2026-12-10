import QtQuick
import QtQuick.Controls
import QtQuick.Effects

// Pill tab switcher with a sliding, glowing gradient highlight.
Rectangle {
    id: root

    required property var theme
    property var model: []
    property int currentIndex: 0
    property string accessibleContext: ""

    signal activated(int index)

    implicitWidth: row.implicitWidth + 8
    implicitHeight: 36
    radius: height / 2
    color: theme.bgChip
    border.color: theme.borderGlass
    border.width: 1

    Accessible.role: Accessible.PageTabList

    Rectangle {
        id: highlight
        readonly property Item target: repeater.count > root.currentIndex ? repeater.itemAt(root.currentIndex) : null
        x: target ? row.x + target.x : 4
        y: 4
        width: target ? target.width : 0
        height: root.height - 8
        radius: height / 2
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0.0; color: root.theme.accent }
            GradientStop { position: 1.0; color: root.theme.accentAlt }
        }
        Behavior on x { NumberAnimation { duration: 260; easing.type: Easing.OutBack; easing.overshoot: 1.1 } }
        Behavior on width { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }

        layer.enabled: true
        layer.effect: MultiEffect {
            shadowEnabled: true
            shadowColor: root.theme.accentGlow
            shadowBlur: 0.8
            blurMax: 24
            shadowOpacity: 0.6
            shadowVerticalOffset: 2
            autoPaddingEnabled: true
        }
    }

    Row {
        id: row
        anchors.verticalCenter: parent.verticalCenter
        x: 4

        Repeater {
            id: repeater
            model: root.model

            Item {
                id: tab
                required property int index
                required property string modelData
                readonly property bool selected: root.currentIndex === index

                width: tabLabel.implicitWidth + 32
                height: root.height - 8
                activeFocusOnTab: true

                Accessible.role: Accessible.PageTab
                Accessible.name: root.accessibleContext.length > 0 ? qsTr("%1 %2 view").arg(root.accessibleContext).arg(modelData) : modelData
                Accessible.checked: selected
                Accessible.onPressAction: root.activated(index)
                Keys.onSpacePressed: root.activated(index)
                Keys.onReturnPressed: root.activated(index)

                Rectangle {
                    anchors.fill: parent
                    radius: height / 2
                    color: !tab.selected && tabMouse.containsMouse ? root.theme.bgHover : "transparent"
                    border.color: tab.activeFocus ? root.theme.focusRing : "transparent"
                    border.width: tab.activeFocus ? 2 : 0
                }

                Label {
                    id: tabLabel
                    anchors.centerIn: parent
                    text: tab.modelData
                    color: tab.selected ? root.theme.textOnAccent : (tabMouse.containsMouse ? root.theme.textPrimary : root.theme.textSecondary)
                    font.pixelSize: 13
                    font.weight: tab.selected ? Font.DemiBold : Font.Medium
                    Behavior on color { ColorAnimation { duration: 160 } }
                }

                MouseArea {
                    id: tabMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.activated(tab.index)
                }
            }
        }
    }
}
