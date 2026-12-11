import QtQuick
import QtQuick.Effects
import Music.Player

// Pill-shaped hover tooltip with an optional keyboard-shortcut chip.
//
// Timing is shared app-wide through TooltipController: the first tooltip
// waits ~450 ms, then hopping to a neighbouring control within a second shows
// the next one after 100 ms. Only one tooltip is ever visible.
//
//     PillToolTip {
//         target: myButton            // defaults to parent
//         theme: root.theme
//         hovered: myButton.hovered
//         pressed: myButton.pressed   // hides it, and keeps it hidden until the pointer leaves
//         text: qsTr("Shuffle")
//         shortcut: "S"               // anything Shortcut.sequences accepts
//     }
Item {
    id: tip

    required property var theme
    property Item target: parent
    property string text: ""
    property var shortcut: undefined
    property bool hovered: false
    property bool pressed: false
    // "auto" flips above the target when it sits in the lower half of the window.
    property string placement: "auto"

    readonly property bool shown: tooltipId !== 0 && TooltipController.activeId === tooltipId

    property int tooltipId: 0
    property bool suppressed: false
    property string displayedText: ""

    readonly property bool wantsHover: hovered
        && !suppressed
        && text.length > 0
        && !!target && target.visible && target.enabled
        && !!target.Window.window && target.Window.window.active

    // The window's content is what gets blurred behind the pill. The bubble
    // itself lives one level up (next to the content item, not inside it) so
    // the live capture never contains the tooltip.
    readonly property Item backdrop: target && target.Window.window ? target.Window.window.contentItem : null
    readonly property Item host: backdrop ? (backdrop.parent || backdrop) : null
    readonly property bool canBlur: !!backdrop && host !== backdrop

    readonly property bool above: {
        if (placement === "above")
            return true
        if (placement === "below")
            return false
        if (!host)
            return false
        const below = anchorRect.y + anchorRect.height + gap + bubble.height
        return anchorRect.y + anchorRect.height / 2 > host.height / 2 || below > host.height - edgePadding
    }

    readonly property real gap: 6
    readonly property real edgePadding: 8

    // Follow the target through moving / scaled ancestors while visible.
    readonly property rect anchorRect: {
        if (!target || !host || !bubble.visible)
            return Qt.rect(0, 0, 0, 0)
        for (let item = target; item && item !== host; item = item.parent) {
            void item.x
            void item.y
            void item.width
            void item.height
            void item.scale
        }
        const a = target.mapToItem(host, 0, 0)
        const b = target.mapToItem(host, target.width, target.height)
        return Qt.rect(Math.min(a.x, b.x), Math.min(a.y, b.y), Math.abs(b.x - a.x), Math.abs(b.y - a.y))
    }

    width: 0
    height: 0
    visible: false
    Accessible.ignored: true

    Component.onCompleted: tooltipId = TooltipController.allocateId()
    Component.onDestruction: {
        showTimer.stop()
        if (tooltipId !== 0)
            TooltipController.hoverExit(tooltipId)
    }

    onPressedChanged: if (pressed) suppressed = true
    onHoveredChanged: if (!hovered) suppressed = false

    onWantsHoverChanged: {
        if (tooltipId === 0)
            return
        if (wantsHover) {
            const delay = TooltipController.hoverEnter(tooltipId)
            if (delay >= 0) {
                showTimer.interval = Math.max(1, delay)
                showTimer.restart()
            }
        } else {
            showTimer.stop()
            TooltipController.hoverExit(tooltipId)
        }
    }

    // Freeze the label while fading out so text swaps don't flash.
    onShownChanged: if (shown) displayedText = text
    onTextChanged: if (shown) displayedText = text

    Timer {
        id: showTimer
        onTriggered: {
            if (tip.wantsHover)
                TooltipController.markShown(tip.tooltipId)
        }
    }

    Shortcut {
        id: shortcutText
        sequences: tip.shortcut !== undefined && tip.shortcut !== "" ? [tip.shortcut] : []
        enabled: false
    }

    readonly property real radius: 14
    readonly property real leftPadding: 12
    // Keep the shortcut chip concentric with the pill's rounded end.
    readonly property real rightPadding: chip.visible ? (bubble.height - chip.height) / 2 : 12

    readonly property color glassTint: theme.isLight ? "#8CFFFFFF" : (theme.isOled ? "#990A0A10" : "#801B1B28")
    readonly property color glassBase: theme.isLight ? "#F7F6FB" : (theme.isOled ? "#000000" : "#0B0B12")
    readonly property color edge: theme.isLight ? "#E6FFFFFF" : "#26FFFFFF"
    readonly property color edgeOuter: theme.isLight ? "#1A17142B" : "#00000000"

    // The bubble lives above the window content so it is never clipped by the
    // target's ancestors; this Item itself stays a zero-size anchor.
    Item {
        id: bubble
        parent: tip.host
        z: 10000
        enabled: false
        visible: tip.shown || opacity > 0.01
        width: Math.ceil(tip.leftPadding + content.implicitWidth + tip.rightPadding)
        height: 28
        x: tip.host ? Math.round(Math.max(tip.edgePadding, Math.min(tip.anchorRect.x + (tip.anchorRect.width - width) / 2,
                                                                    tip.host.width - width - tip.edgePadding))) : 0
        y: Math.round(tip.above ? tip.anchorRect.y - height - tip.gap
                                : tip.anchorRect.y + tip.anchorRect.height + tip.gap)

        opacity: tip.shown ? 1 : 0
        scale: tip.shown ? 1 : 0.94
        transformOrigin: tip.above ? Item.Bottom : Item.Top

        Behavior on opacity {
            NumberAnimation {
                duration: tip.shown ? 140 : 100
                easing.type: tip.shown ? Easing.OutCubic : Easing.InQuad
            }
        }
        Behavior on scale {
            NumberAnimation {
                duration: tip.shown ? 160 : 100
                easing.type: tip.shown ? Easing.OutBack : Easing.InQuad
                easing.overshoot: 1.4
            }
        }

        // Soft drop shadow.
        Rectangle {
            id: shadowShape
            anchors.fill: parent
            radius: tip.radius
            color: tip.glassBase
            visible: false
        }
        MultiEffect {
            anchors.fill: shadowShape
            source: shadowShape
            autoPaddingEnabled: true
            shadowEnabled: true
            shadowColor: tip.theme.isLight ? "#3317142B" : "#8C000000"
            shadowBlur: 0.6
            blurMax: 24
            shadowVerticalOffset: 4
        }

        // Frosted glass: live capture of the content behind the pill, blurred,
        // tinted toward the theme and clipped to the pill shape.
        ShaderEffectSource {
            id: backdropCapture
            sourceItem: tip.canBlur && bubble.visible ? tip.backdrop : null
            sourceRect: tip.backdrop
                ? Qt.rect(bubble.x - tip.backdrop.x, bubble.y - tip.backdrop.y, bubble.width, bubble.height)
                : Qt.rect(0, 0, 0, 0)
            width: bubble.width
            height: bubble.height
            live: true
            visible: false
        }

        Item {
            id: glass
            anchors.fill: parent
            visible: false
            layer.enabled: bubble.visible

            Rectangle {
                anchors.fill: parent
                color: tip.glassBase
            }
            MultiEffect {
                anchors.fill: parent
                visible: tip.canBlur
                source: backdropCapture
                autoPaddingEnabled: false
                blurEnabled: true
                blur: 1.0
                blurMax: 32
                saturation: 0.35
            }
            Rectangle {
                anchors.fill: parent
                color: tip.canBlur ? tip.glassTint : Qt.alpha(tip.glassTint, 0.95)
            }
        }

        Rectangle {
            id: pillMask
            anchors.fill: parent
            radius: tip.radius
            visible: false
            layer.enabled: bubble.visible
        }

        MultiEffect {
            anchors.fill: parent
            source: glass
            maskEnabled: true
            maskSource: pillMask
            maskThresholdMin: 0.5
            maskSpreadAtMin: 1.0
        }

        // Hairline borders: a faint outer line for contrast on light
        // backgrounds and a light inner edge that catches the "glass".
        Rectangle {
            anchors.fill: parent
            anchors.margins: -1
            radius: tip.radius + 1
            color: "transparent"
            border.color: tip.edgeOuter
            border.width: 1
        }
        Rectangle {
            anchors.fill: parent
            radius: tip.radius
            color: "transparent"
            border.color: tip.edge
            border.width: 1
        }

        Row {
            id: content
            anchors.left: parent.left
            anchors.leftMargin: tip.leftPadding
            anchors.verticalCenter: parent.verticalCenter
            spacing: 8

            Text {
                anchors.verticalCenter: parent.verticalCenter
                width: Math.min(implicitWidth, 320)
                text: tip.displayedText
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: tip.theme.textPrimary
                font.pixelSize: 12
                font.weight: Font.Medium
            }

            Rectangle {
                id: chip
                anchors.verticalCenter: parent.verticalCenter
                visible: shortcutLabel.text.length > 0
                width: Math.max(height, shortcutLabel.implicitWidth + 12)
                height: 18
                radius: height / 2
                color: tip.theme.isLight ? "#140F0A2A" : "#1AFFFFFF"
                border.color: tip.theme.isLight ? "#0F0F0A2A" : "#0FFFFFFF"
                border.width: 1

                Text {
                    id: shortcutLabel
                    anchors.centerIn: parent
                    text: shortcutText.nativeText
                    textFormat: Text.PlainText
                    color: tip.theme.textSecondary
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                }
            }
        }
    }
}
