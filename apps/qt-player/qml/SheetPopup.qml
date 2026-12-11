import QtQuick
import QtQuick.Controls
import QtQuick.Effects

// Shared shell for the app's modal sheets: a frosted card that springs in over a
// blurred, dimmed copy of the window. Subclasses set width/height and contentItem.
Popup {
    id: root

    required property var theme

    // Items captured for the blurred backdrop (the window background and its content item).
    property Item backdropItem: null
    property Item contentSourceItem: null

    parent: Overlay.overlay
    anchors.centerIn: Overlay.overlay
    modal: true
    focus: true
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
    padding: 0

    // ── Backdrop: the live window, blurred and dimmed ──
    Overlay.modal: Item {
        // Popup drives the dimmer's opacity 0 <-> 1 through QML, so this fades it.
        Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

        Item {
            id: snapshot
            anchors.fill: parent
            visible: false

            Rectangle {
                anchors.fill: parent
                color: root.theme.bgWindow
            }
            ShaderEffectSource {
                anchors.fill: parent
                sourceItem: root.visible ? root.backdropItem : null
                live: root.visible
                // Half resolution: the blur hides the detail and this keeps it cheap.
                textureSize: Qt.size(Math.max(1, width / 2), Math.max(1, height / 2))
            }
            ShaderEffectSource {
                x: root.contentSourceItem ? root.contentSourceItem.x : 0
                y: root.contentSourceItem ? root.contentSourceItem.y : 0
                width: root.contentSourceItem ? root.contentSourceItem.width : 0
                height: root.contentSourceItem ? root.contentSourceItem.height : 0
                sourceItem: root.visible ? root.contentSourceItem : null
                live: root.visible
                textureSize: Qt.size(Math.max(1, width / 2), Math.max(1, height / 2))
            }
        }

        MultiEffect {
            anchors.fill: parent
            source: snapshot
            autoPaddingEnabled: false
            blurEnabled: true
            blur: 1.0
            blurMax: 48
            blurMultiplier: 0.8
            saturation: 0.15
        }

        Rectangle {
            anchors.fill: parent
            color: root.theme.modalScrim
        }
    }

    enter: Transition {
        ParallelAnimation {
            NumberAnimation { property: "opacity"; from: 0.0; to: 1.0; duration: 180; easing.type: Easing.OutCubic }
            NumberAnimation { property: "scale"; from: 0.94; to: 1.0; duration: 260; easing.type: Easing.OutBack; easing.overshoot: 1.2 }
        }
    }
    exit: Transition {
        ParallelAnimation {
            NumberAnimation { property: "opacity"; from: 1.0; to: 0.0; duration: 140; easing.type: Easing.InCubic }
            NumberAnimation { property: "scale"; from: 1.0; to: 0.97; duration: 140; easing.type: Easing.InCubic }
        }
    }

    background: Item {
        // Soft drop shadow under the card. Analytic (no texture), so it follows the card as the
        // popup grows; a MultiEffect over a hidden source kept its first size and left the
        // bottom of a taller card unpainted.
        RectangularShadow {
            anchors.fill: parent
            radius: 20
            offset.y: 14
            blur: 48
            color: root.theme.modalShadow
        }
        Rectangle {
            anchors.fill: parent
            radius: 20
            color: root.theme.bgModal
        }
        // Faint accent glow along the top edge, tinted by the playing cover
        Rectangle {
            anchors.fill: parent
            radius: 20
            gradient: Gradient {
                GradientStop { position: 0.0; color: root.theme.withAlpha(root.theme.accent, root.theme.isLight ? 0.07 : 0.12) }
                GradientStop { position: 0.35; color: "transparent" }
            }
        }
        Rectangle {
            anchors.fill: parent
            radius: 20
            color: "transparent"
            border.width: 1
            border.color: root.theme.borderGlass
        }
    }
}
