import QtQuick
import QtQuick.Controls
import QtQuick.Effects

// Round icon button. `primary` gives the gradient + glow treatment (Play);
// `active` tints it with the accent and shows a small dot (Shuffle on, Queue open).
Item {
    id: root

    required property var theme
    property string icon: ""
    property string tooltip: ""
    // Optional key sequence shown as a chip in the tooltip, e.g. "S" or "Ctrl+Right".
    property var tooltipShortcut: undefined
    property bool active: false
    property bool primary: false
    // Resting chip background (soft fill + hairline) instead of fully transparent
    property bool tonal: false
    property int size: primary ? 46 : 34
    property int iconSize: primary ? 20 : 17
    property string text: ""

    signal clicked()

    readonly property bool hovered: mouse.containsMouse
    readonly property bool pressed: mouse.pressed

    implicitWidth: text.length > 0 ? Math.max(size, contentRow.implicitWidth + 24) : size
    implicitHeight: size
    opacity: enabled ? 1.0 : 0.35
    activeFocusOnTab: enabled

    Accessible.role: Accessible.Button
    Accessible.name: tooltip.length > 0 ? tooltip : text
    Accessible.checkable: false
    Accessible.onPressAction: if (root.enabled) root.clicked()

    Keys.onSpacePressed: if (root.enabled) root.clicked()
    Keys.onReturnPressed: if (root.enabled) root.clicked()

    scale: pressed ? 0.9 : (hovered && primary ? 1.06 : 1.0)
    Behavior on scale { NumberAnimation { duration: 160; easing.type: Easing.OutBack } }
    Behavior on opacity { NumberAnimation { duration: 120 } }

    Rectangle {
        id: bg
        anchors.fill: parent
        radius: height / 2
        color: root.primary
               ? root.theme.accent
               : (root.active
                  ? root.theme.navSelected
                  : (root.pressed ? root.theme.bgPressed
                                  : (root.hovered ? root.theme.bgHover : (root.tonal ? root.theme.bgChip : "transparent"))))
        border.color: root.tonal && !root.primary ? root.theme.borderGlass : "transparent"
        border.width: root.tonal && !root.primary ? 1 : 0
        gradient: root.primary ? accentGradient : null
        Behavior on color { ColorAnimation { duration: 120 } }

        layer.enabled: root.primary
        layer.effect: MultiEffect {
            shadowEnabled: true
            shadowColor: root.theme.accentGlow
            shadowBlur: 1.0
            blurMax: 32
            shadowOpacity: root.hovered ? 1.0 : 0.7
            shadowVerticalOffset: 3
            autoPaddingEnabled: true
        }
    }

    Gradient {
        id: accentGradient
        orientation: Gradient.Horizontal
        GradientStop { position: 0.0; color: root.theme.accent }
        GradientStop { position: 1.0; color: root.theme.accentAlt }
    }

    // Keyboard focus ring
    Rectangle {
        anchors.fill: parent
        anchors.margins: -3
        radius: height / 2
        color: "transparent"
        border.color: root.theme.focusRing
        border.width: 2
        visible: root.activeFocus
    }

    Row {
        id: contentRow
        anchors.centerIn: parent
        spacing: 6

        Glyph {
            visible: root.icon.length > 0
            anchors.verticalCenter: parent.verticalCenter
            width: root.iconSize
            height: root.iconSize
            name: root.icon
            color: root.primary
                   ? root.theme.textOnAccent
                   : (root.active ? root.theme.accentBright
                                  : (root.hovered ? root.theme.textPrimary : root.theme.textSecondary))
        }

        Label {
            id: label
            visible: root.text.length > 0
            anchors.verticalCenter: parent.verticalCenter
            text: root.text
            font.pixelSize: 12
            font.weight: Font.DemiBold
            color: root.primary ? root.theme.textOnAccent
                                : (root.active ? root.theme.accentBright : (root.hovered ? root.theme.textPrimary : root.theme.textSecondary))
        }
    }

    // Small "on" indicator dot
    Rectangle {
        visible: root.active && !root.primary
        width: 4
        height: 4
        radius: 2
        color: root.theme.accentBright
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.bottom
        anchors.topMargin: 2
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: root.clicked()
    }

    Loader {
        active: root.tooltip.length > 0 && Qt.platform.os !== "ios" && Qt.platform.os !== "android"
        sourceComponent: PillToolTip {
            target: root
            theme: root.theme
            hovered: root.hovered
            pressed: root.pressed
            text: root.tooltip
            shortcut: root.tooltipShortcut
        }
    }
}
