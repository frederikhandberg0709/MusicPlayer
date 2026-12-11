import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtQuick.Layouts

// Adaptive context menu:
// - Desktop (macOS/Windows/Linux): native OS Menu (Popup.Native).
// - Mobile (iOS/Android): frosted bottom Action Sheet styled like iOS/Apple Music,
//   avoiding Qt's iOS native wheel-picker Menu implementation.
Item {
    id: root

    required property var theme
    property string headerTitle: ""
    property string headerSubtitle: ""
    property string headerArtworkUrl: ""
    property var items: []

    readonly property bool isMobile: Qt.platform.os === "ios" || Qt.platform.os === "android"
    readonly property bool opened: isMobile ? mobileSheet.opened : desktopMenu.opened

    visible: false

    function close() {
        if (isMobile)
            mobileSheet.close()
        else
            desktopMenu.close()
    }

    function popup(sourceItem, x, y) {
        var list = root.items || []
        if (list.length === 0)
            return

        if (isMobile) {
            mobileSheet.snapshotTitle = root.headerTitle || ""
            mobileSheet.snapshotSubtitle = root.headerSubtitle || ""
            mobileSheet.snapshotArtworkUrl = root.headerArtworkUrl || ""
            mobileSheet.snapshotItems = list.slice()
            mobileSheet.open()
            return
        }

        // Rebuild native desktop menu items right before opening.
        while (desktopMenu.count > 0) {
            var oldItem = desktopMenu.takeItem(0)
            if (oldItem)
                oldItem.destroy()
        }

        for (var i = 0; i < list.length; i++) {
            var entry = list[i]
            if (!entry)
                continue
            if (entry.separator) {
                desktopMenu.addItem(separatorComponent.createObject(desktopMenu))
            } else {
                var enabledVal = entry.enabled === undefined ? true : !!entry.enabled
                var checkableVal = !!entry.checkable
                var checkedVal = !!entry.checked
                var mi = menuItemComponent.createObject(desktopMenu, {
                    text: entry.text || "",
                    enabled: enabledVal,
                    checkable: checkableVal,
                    checked: checkedVal,
                    triggerFn: entry.triggered || null
                })
                desktopMenu.addItem(mi)
            }
        }

        if (sourceItem !== undefined && sourceItem !== null) {
            desktopMenu.popup(sourceItem, x !== undefined ? x : 0, y !== undefined ? y : 0)
        } else {
            desktopMenu.popup()
        }
    }

    Component {
        id: menuItemComponent
        MenuItem {
            property var triggerFn: null
            onTriggered: {
                if (triggerFn)
                    triggerFn()
            }
        }
    }

    Component {
        id: separatorComponent
        MenuSeparator {}
    }

    Menu {
        id: desktopMenu
        popupType: root.isMobile ? Popup.Item : Popup.Native
    }

    Popup {
        id: mobileSheet
        parent: Overlay.overlay
        x: 0
        y: parent ? parent.height - height : 0
        width: parent ? parent.width : 360
        implicitHeight: sheetColumn.implicitHeight + 44
        modal: true
        focus: true
        padding: 0
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

        property string snapshotTitle: ""
        property string snapshotSubtitle: ""
        property string snapshotArtworkUrl: ""
        property var snapshotItems: []

        readonly property color sheetBg: root.theme.isLight
            ? "#F7FFFFFF"
            : (root.theme.isOled ? "#F7111118" : "#F51A1A28")
        readonly property var hostWindow: root.ApplicationWindow.window

        Overlay.modal: Item {
            Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

            Item {
                id: menuBackdropSnapshot
                anchors.fill: parent
                visible: false

                Rectangle {
                    anchors.fill: parent
                    color: root.theme.bgWindow
                }
                ShaderEffectSource {
                    anchors.fill: parent
                    sourceItem: mobileSheet.visible && mobileSheet.hostWindow ? mobileSheet.hostWindow.background : null
                    live: mobileSheet.visible
                    textureSize: Qt.size(Math.max(1, width / 2), Math.max(1, height / 2))
                }
                ShaderEffectSource {
                    x: mobileSheet.hostWindow && mobileSheet.hostWindow.contentItem ? mobileSheet.hostWindow.contentItem.x : 0
                    y: mobileSheet.hostWindow && mobileSheet.hostWindow.contentItem ? mobileSheet.hostWindow.contentItem.y : 0
                    width: mobileSheet.hostWindow && mobileSheet.hostWindow.contentItem ? mobileSheet.hostWindow.contentItem.width : 0
                    height: mobileSheet.hostWindow && mobileSheet.hostWindow.contentItem ? mobileSheet.hostWindow.contentItem.height : 0
                    sourceItem: mobileSheet.visible && mobileSheet.hostWindow ? mobileSheet.hostWindow.contentItem : null
                    live: mobileSheet.visible
                    textureSize: Qt.size(Math.max(1, width / 2), Math.max(1, height / 2))
                }
            }

            MultiEffect {
                anchors.fill: parent
                source: menuBackdropSnapshot
                autoPaddingEnabled: false
                blurEnabled: true
                blur: 1.0
                blurMax: 48
                blurMultiplier: 0.85
                saturation: 0.15
            }

            Rectangle {
                anchors.fill: parent
                color: root.theme.modalScrim
            }
        }

        background: Item {}

        enter: Transition {
            ParallelAnimation {
                NumberAnimation { property: "opacity"; from: 0.0; to: 1.0; duration: 180; easing.type: Easing.OutCubic }
                NumberAnimation { target: sheetSlide; property: "y"; from: 260; to: 0; duration: 280; easing.type: Easing.OutQuint }
            }
        }
        exit: Transition {
            ParallelAnimation {
                NumberAnimation { property: "opacity"; from: 1.0; to: 0.0; duration: 150; easing.type: Easing.InCubic }
                NumberAnimation { target: sheetSlide; property: "y"; from: 0; to: 220; duration: 180; easing.type: Easing.InCubic }
            }
        }

        contentItem: Item {
            implicitWidth: mobileSheet.width
            implicitHeight: sheetColumn.implicitHeight + 44

            Column {
                id: sheetColumn
                transform: Translate { id: sheetSlide; y: 0 }
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.leftMargin: 12
                anchors.rightMargin: 12
                anchors.bottomMargin: 32
                spacing: 10

                // Primary action card (header + actions)
                Item {
                    width: parent.width
                    height: actionsCol.implicitHeight

                    RectangularShadow {
                        anchors.fill: parent
                        radius: 18
                        offset.y: 10
                        blur: 36
                        color: root.theme.modalShadow
                    }

                    Rectangle {
                        anchors.fill: parent
                        radius: 18
                        color: mobileSheet.sheetBg
                        border.width: 1
                        border.color: root.theme.borderGlass
                        clip: true

                        // Subtle top accent sheen
                        Rectangle {
                            anchors.fill: parent
                            radius: 18
                            gradient: Gradient {
                                GradientStop { position: 0.0; color: root.theme.withAlpha(root.theme.accent, root.theme.isLight ? 0.06 : 0.10) }
                                GradientStop { position: 0.35; color: "transparent" }
                            }
                        }

                        Column {
                            id: actionsCol
                            width: parent.width
                            spacing: 0

                        // Optional context header (track/playlist artwork + title + subtitle)
                        Item {
                            visible: mobileSheet.snapshotTitle.length > 0
                            width: parent.width
                            height: visible ? 68 : 0

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 16
                                anchors.rightMargin: 16
                                spacing: 12

                                ArtworkImage {
                                    visible: mobileSheet.snapshotArtworkUrl.length > 0
                                    Layout.preferredWidth: 42
                                    Layout.preferredHeight: 42
                                    theme: root.theme
                                    source: mobileSheet.snapshotArtworkUrl
                                    radius: 8
                                    sourceSize: 128
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2

                                    Label {
                                        Layout.fillWidth: true
                                        text: mobileSheet.snapshotTitle
                                        color: root.theme.textPrimary
                                        font.pixelSize: 15
                                        font.weight: Font.DemiBold
                                        elide: Text.ElideRight
                                    }

                                    Label {
                                        visible: mobileSheet.snapshotSubtitle.length > 0
                                        Layout.fillWidth: true
                                        text: mobileSheet.snapshotSubtitle
                                        color: root.theme.textSecondary
                                        font.pixelSize: 12
                                        elide: Text.ElideRight
                                    }
                                }
                            }

                            Rectangle {
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.bottom: parent.bottom
                                height: 1
                                color: root.theme.borderSubtle
                            }
                        }

                        // Action items
                        Repeater {
                            model: mobileSheet.snapshotItems

                            delegate: Item {
                                id: sheetRow
                                required property int index
                                required property var modelData
                                readonly property bool isSep: !!(modelData && modelData.separator)
                                readonly property bool isEnabled: modelData && (modelData.enabled === undefined ? true : !!modelData.enabled)
                                readonly property bool isDestructive: !!(modelData && modelData.destructive)
                                readonly property bool isChecked: !!(modelData && modelData.checked)

                                width: actionsCol.width
                                height: isSep ? 6 : 52

                                // Group separator bar
                                Rectangle {
                                    visible: sheetRow.isSep
                                    anchors.fill: parent
                                    color: root.theme.isLight ? Qt.rgba(0, 0, 0, 0.04) : Qt.rgba(1, 1, 1, 0.04)
                                }

                                // Interactive action row
                                Rectangle {
                                    visible: !sheetRow.isSep
                                    anchors.fill: parent
                                    color: rowTap.pressed && sheetRow.isEnabled
                                        ? root.theme.bgPressed
                                        : "transparent"

                                    RowLayout {
                                        anchors.fill: parent
                                        anchors.leftMargin: 18
                                        anchors.rightMargin: 18
                                        spacing: 12

                                        Label {
                                            Layout.fillWidth: true
                                            text: sheetRow.modelData ? (sheetRow.modelData.text || "") : ""
                                            color: !sheetRow.isEnabled
                                                ? root.theme.textMuted
                                                : (sheetRow.isDestructive
                                                    ? "#FF453A"
                                                    : (sheetRow.isChecked ? root.theme.accentBright : root.theme.textPrimary))
                                            font.pixelSize: 16
                                            font.weight: sheetRow.isChecked ? Font.DemiBold : Font.Normal
                                            elide: Text.ElideRight
                                        }

                                        Label {
                                            visible: sheetRow.isChecked
                                            text: "✓"
                                            color: root.theme.accentBright
                                            font.pixelSize: 17
                                            font.weight: Font.Bold
                                        }
                                    }

                                    // Hairline divider between adjacent action rows
                                    Rectangle {
                                        visible: {
                                            var next = mobileSheet.snapshotItems[sheetRow.index + 1]
                                            return next !== undefined && !next.separator
                                        }
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.leftMargin: 16
                                        anchors.rightMargin: 16
                                        anchors.bottom: parent.bottom
                                        height: 1
                                        color: root.theme.borderSubtle
                                    }

                                    MouseArea {
                                        id: rowTap
                                        anchors.fill: parent
                                        enabled: sheetRow.isEnabled
                                        onClicked: {
                                            var fn = sheetRow.modelData ? sheetRow.modelData.triggered : null
                                            mobileSheet.close()
                                            if (fn)
                                                fn()
                                        }
                                    }
                                }
                            }
                        }
                    }
                    }
                }

                // Classic iOS separate Cancel button
                Item {
                    width: parent.width
                    height: 54

                    RectangularShadow {
                        anchors.fill: parent
                        radius: 18
                        offset.y: 8
                        blur: 28
                        color: root.theme.modalShadow
                    }

                    Rectangle {
                        anchors.fill: parent
                        radius: 18
                        color: cancelTap.pressed ? root.theme.bgPressed : mobileSheet.sheetBg
                        border.width: 1
                        border.color: root.theme.borderGlass

                        Label {
                            anchors.centerIn: parent
                            text: qsTr("Cancel")
                            color: root.theme.accentBright
                            font.pixelSize: 17
                            font.weight: Font.DemiBold
                        }

                        MouseArea {
                            id: cancelTap
                            anchors.fill: parent
                            onClicked: mobileSheet.close()
                        }
                    }
                }
            }
        }
    }
}
