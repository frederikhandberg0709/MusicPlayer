import QtQuick
import QtQuick.Controls
import QtQuick.Effects

// Pill tab switcher with a sliding, glowing gradient highlight.
Rectangle {
    id: root

    // Animations stay off until the first layout pass so the highlight
    // doesn't sweep in from x=0 when the view appears.
    property bool _animate: false
    Component.onCompleted: Qt.callLater(function() { root._animate = true })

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
        // Same curve for x and width so both edges travel together, no overshoot.
        Behavior on x {
            enabled: root._animate
            NumberAnimation { duration: 240; easing.type: Easing.OutQuart }
        }
        Behavior on width {
            enabled: root._animate
            NumberAnimation { duration: 240; easing.type: Easing.OutQuart }
        }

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
                readonly property bool hovered: tabMouse.containsMouse
                readonly property bool pressed: tabMouse.pressed

                // Size from the bold metrics so the tab doesn't change width
                // (and nudge its neighbours) when the weight flips on selection.
                width: Math.ceil(boldMetrics.advanceWidth) + 32
                height: root.height - 8
                activeFocusOnTab: true

                Accessible.role: Accessible.PageTab
                Accessible.name: root.accessibleContext.length > 0 ? qsTr("%1 %2 view").arg(root.accessibleContext).arg(modelData) : modelData
                Accessible.checked: selected
                Accessible.onPressAction: root.activated(index)
                Keys.onSpacePressed: root.activated(index)
                Keys.onReturnPressed: root.activated(index)

                TextMetrics {
                    id: boldMetrics
                    font.family: tabLabel.font.family
                    font.pixelSize: 13
                    font.weight: Font.DemiBold
                    text: tab.modelData
                }

                // Hover / press pill for unselected tabs. Fades in rather than
                // snapping, and dips slightly on press for tactile feedback.
                Rectangle {
                    anchors.fill: parent
                    radius: height / 2
                    color: tab.pressed ? root.theme.bgPressed : root.theme.bgHover
                    opacity: !tab.selected && (tab.hovered || tab.pressed) ? 1 : 0
                    scale: tab.pressed && !tab.selected ? 0.96 : 1
                    Behavior on opacity { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
                    Behavior on scale { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
                    Behavior on color { ColorAnimation { duration: 100 } }
                }

                // Focus ring
                Rectangle {
                    anchors.fill: parent
                    radius: height / 2
                    color: "transparent"
                    border.color: root.theme.focusRing
                    border.width: 2
                    visible: tab.activeFocus
                }

                Label {
                    id: tabLabel
                    anchors.centerIn: parent
                    text: tab.modelData
                    color: tab.selected ? root.theme.textOnAccent : (tab.hovered ? root.theme.textPrimary : root.theme.textSecondary)
                    font.pixelSize: 13
                    font.weight: tab.selected ? Font.DemiBold : Font.Medium
                    Behavior on color { ColorAnimation { duration: 180; easing.type: Easing.OutCubic } }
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
