import QtQuick
import QtQuick.Controls

// Native desktop OS context menu (Popup.Native) for macOS, Windows, and Linux.
Item {
    id: root

    required property var theme
    property string headerTitle: ""
    property string headerSubtitle: ""
    property string headerArtworkUrl: ""
    property var items: []

    // Platform name for the "show this file in the file browser" action.
    readonly property string revealInFileManagerText: Qt.platform.os === "osx"
        ? qsTr("Reveal in Finder")
        : (Qt.platform.os === "windows" ? qsTr("Show in Explorer") : qsTr("Show in File Manager"))

    readonly property bool opened: desktopMenu.opened

    visible: false

    function close() {
        desktopMenu.close()
    }

    function popup(sourceItem, x, y) {
        var list = root.items || []
        if (list.length === 0)
            return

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
        popupType: Popup.Native
    }
}
