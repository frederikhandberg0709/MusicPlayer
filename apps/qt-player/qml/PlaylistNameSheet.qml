import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// Name a playlist: create a new one or rename an existing one.
// Same frosted sheet as "Add to playlist" (SheetPopup).
SheetPopup {
    id: root

    // "create" or "rename"
    property string mode: "create"
    // Current name when renaming (prefilled and selected)
    property string currentName: ""
    // Existing playlists, for the "already have one called…" hint
    property var playlists: []

    signal submitted(string name)

    readonly property bool renaming: mode === "rename"
    readonly property string trimmedName: nameField.text.trim()
    readonly property bool duplicateName: {
        var n = trimmedName.toLowerCase()
        if (n.length === 0 || (renaming && n === currentName.trim().toLowerCase()))
            return false
        for (var i = 0; i < playlists.length; i++) {
            if (String(playlists[i].name).trim().toLowerCase() === n)
                return true
        }
        return false
    }
    readonly property bool canSubmit: trimmedName.length > 0
        && !(renaming && trimmedName === currentName.trim())

    function openCreate() {
        mode = "create"
        currentName = ""
        open()
    }

    function openRename(name) {
        mode = "rename"
        currentName = name
        open()
    }

    function submit() {
        if (!canSubmit)
            return
        var name = trimmedName
        close()
        submitted(name)
    }

    onAboutToShow: nameField.text = renaming ? currentName : ""
    onOpened: {
        nameField.forceActiveFocus()
        if (renaming)
            nameField.selectAll()
    }

    width: Math.min((parent ? parent.width : 460) - 32, 420)
    height: contentItem.implicitHeight

    contentItem: ColumnLayout {
        spacing: 0
        Accessible.role: Accessible.Dialog
        Accessible.name: root.renaming ? qsTr("Rename playlist") : qsTr("New playlist")

        // ── Header ──
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: 20
            Layout.rightMargin: 12
            Layout.topMargin: 20
            spacing: 14

            // Playlist tile, matching the rows in "Add to playlist"
            Rectangle {
                Layout.preferredWidth: 52
                Layout.preferredHeight: 52
                radius: root.theme.radiusMd
                gradient: Gradient {
                    orientation: Gradient.Vertical
                    GradientStop { position: 0.0; color: root.theme.withAlpha(root.theme.accent, root.theme.isLight ? 0.18 : 0.28) }
                    GradientStop { position: 1.0; color: root.theme.withAlpha(root.theme.accentAlt, root.theme.isLight ? 0.12 : 0.20) }
                }

                Glyph {
                    anchors.centerIn: parent
                    width: 22
                    height: 22
                    name: "playlists"
                    color: root.theme.textAccent
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 2

                Label {
                    text: root.renaming ? qsTr("RENAME PLAYLIST") : qsTr("NEW PLAYLIST")
                    color: root.theme.textMuted
                    font.pixelSize: 10
                    font.weight: Font.DemiBold
                    font.letterSpacing: 1.2
                }
                Label {
                    Layout.fillWidth: true
                    // Live preview of the name as it's typed
                    text: root.trimmedName.length > 0
                          ? root.trimmedName
                          : (root.renaming ? root.currentName : qsTr("Untitled playlist"))
                    color: root.trimmedName.length > 0 || root.renaming ? root.theme.textPrimary : root.theme.textMuted
                    font.pixelSize: 16
                    font.weight: Font.DemiBold
                    elide: Text.ElideRight
                    Behavior on color { ColorAnimation { duration: 120 } }
                }
            }

            IconButton {
                theme: root.theme
                icon: "close"
                tooltip: qsTr("Close")
                tooltipShortcut: "Esc"
                size: 30
                iconSize: 14
                Layout.alignment: Qt.AlignTop
                onClicked: root.close()
            }
        }

        // ── Name field ──
        Rectangle {
            Layout.fillWidth: true
            Layout.leftMargin: 16
            Layout.rightMargin: 16
            Layout.topMargin: 18
            Layout.preferredHeight: 46
            radius: 23
            color: root.theme.bgChip
            border.width: 1
            border.color: root.duplicateName ? root.theme.warningBorder
                        : (nameField.activeFocus ? root.theme.borderAccent : root.theme.borderGlass)
            Behavior on border.color { ColorAnimation { duration: 120 } }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 16
                anchors.rightMargin: 16
                spacing: 8

                TextField {
                    id: nameField
                    Layout.fillWidth: true
                    placeholderText: qsTr("Playlist name, e.g. Late Night FLAC")
                    placeholderTextColor: root.theme.textMuted
                    color: root.theme.textPrimary
                    selectionColor: root.theme.withAlpha(root.theme.accent, 0.45)
                    selectedTextColor: root.theme.textPrimary
                    font.pixelSize: 13
                    background: null
                    leftPadding: 0
                    rightPadding: 0
                    maximumLength: 120
                    Accessible.role: Accessible.EditableText
                    Accessible.name: qsTr("Playlist name")
                    onAccepted: root.submit()
                }

                // Clear button once there's text
                IconButton {
                    visible: nameField.text.length > 0
                    theme: root.theme
                    size: 24
                    iconSize: 12
                    icon: "close"
                    tooltip: qsTr("Clear name")
                    onClicked: {
                        nameField.clear()
                        nameField.forceActiveFocus()
                    }
                }
            }
        }

        // ── Hint: duplicate warning, otherwise what a playlist is ──
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: 22
            Layout.rightMargin: 22
            Layout.topMargin: 10
            spacing: 6

            Glyph {
                visible: root.duplicateName
                Layout.preferredWidth: 13
                Layout.preferredHeight: 13
                Layout.alignment: Qt.AlignTop
                Layout.topMargin: 1
                name: "alert"
                color: root.theme.warningText
            }

            Label {
                Layout.fillWidth: true
                text: root.duplicateName
                      ? qsTr("You already have a playlist called \"%1\".").arg(root.trimmedName)
                      : qsTr("Playlists point to your files. Nothing is copied.")
                color: root.duplicateName ? root.theme.warningText : root.theme.textMuted
                font.pixelSize: 12
                wrapMode: Text.Wrap
            }
        }

        // ── Actions ──
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: 16
            Layout.rightMargin: 16
            Layout.topMargin: 20
            Layout.bottomMargin: 16
            spacing: 8

            Item { Layout.fillWidth: true }

            IconButton {
                theme: root.theme
                tonal: true
                size: 36
                text: qsTr("Cancel")
                onClicked: root.close()
            }

            IconButton {
                theme: root.theme
                primary: true
                size: 36
                iconSize: 14
                icon: root.renaming ? "check" : "plus"
                text: root.renaming ? qsTr("Save") : qsTr("Create")
                tooltip: root.renaming ? qsTr("Save new name") : qsTr("Create playlist")
                enabled: root.canSubmit
                onClicked: root.submit()
            }
        }
    }
}
