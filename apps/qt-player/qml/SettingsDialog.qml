import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Music.Player

Dialog {
    id: root

    required property var player
    required property var theme
    required property var foldersModel
    required property var themeOptions

    signal requestAddFolder()
    signal requestOpenFile()
    signal requestOpenShortcuts()

    title: qsTr("Settings")
    modal: true
    anchors.centerIn: Overlay.overlay
    standardButtons: Dialog.Close
    width: Math.min(parent ? parent.width - 32 : 480, 500)
    height: Math.min(parent ? parent.height - 64 : 520, 520)

    ScrollView {
        id: settingsScrollView
        anchors.fill: parent
        clip: true

        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
        ScrollBar.vertical: OverlayScrollBar {
            parent: settingsScrollView
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.right: parent.right
        }

        Flickable {
            id: settingsFlick
            contentWidth: width
            contentHeight: settingsContent.implicitHeight
            flickableDirection: Flickable.VerticalFlick
            boundsBehavior: Flickable.StopAtBounds
            Component.onCompleted: ScrollPhysics.installOverscrollFilter(settingsFlick)

            ColumnLayout {
                id: settingsContent
                width: settingsFlick.width
                spacing: 16

                // Appearance section
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Label {
                        text: qsTr("Appearance")
                        color: root.theme.textPrimary
                        font.pixelSize: 14
                        font.weight: Font.DemiBold
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: appearanceCol.implicitHeight + 24
                        radius: 8
                        color: root.theme.bgSurfaceAlt
                        border.color: root.theme.borderSubtle
                        border.width: 1

                        ColumnLayout {
                            id: appearanceCol
                            anchors.fill: parent
                            anchors.margins: 12
                            spacing: 8

                            Label {
                                text: qsTr("Theme")
                                color: root.theme.textSecondary
                                font.pixelSize: 12
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 6

                                Repeater {
                                    model: root.themeOptions
                                    delegate: Button {
                                        required property var modelData
                                        Layout.fillWidth: true
                                        implicitHeight: 34
                                        text: modelData.label
                                        highlighted: root.player.themeMode === modelData.key
                                        Accessible.role: Accessible.Button
                                        Accessible.name: qsTr("Switch to %1 theme").arg(modelData.label)
                                        Accessible.checked: root.player.themeMode === modelData.key
                                        onClicked: root.player.applyThemeMode(modelData.key)
                                    }
                                }
                            }
                        }
                    }
                }

                // Library & Files section
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Label {
                        text: qsTr("Library & Files")
                        color: root.theme.textPrimary
                        font.pixelSize: 14
                        font.weight: Font.DemiBold
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: libraryCol.implicitHeight + 24
                        radius: 8
                        color: root.theme.bgSurfaceAlt
                        border.color: root.theme.borderSubtle
                        border.width: 1

                        ColumnLayout {
                            id: libraryCol
                            anchors.fill: parent
                            anchors.margins: 12
                            spacing: 10

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8

                                Label {
                                    Layout.fillWidth: true
                                    text: qsTr("Watched Music Folders (%1)").arg(root.foldersModel.length)
                                    color: root.theme.textSecondary
                                    font.pixelSize: 12
                                }

                                Button {
                                    text: qsTr("Rescan")
                                    enabled: !root.player.libraryScanning && root.foldersModel.length > 0
                                    onClicked: root.player.rescanLibrary()
                                }

                                Button {
                                    text: qsTr("Add Folder...")
                                    highlighted: true
                                    onClicked: root.requestAddFolder()
                                }
                            }

                            Label {
                                visible: root.foldersModel.length === 0
                                Layout.fillWidth: true
                                text: qsTr("No watched folders yet. Add a folder to automatically scan and watch for audio files.")
                                color: root.theme.textMuted
                                font.pixelSize: 12
                                wrapMode: Text.Wrap
                            }

                            Repeater {
                                model: root.foldersModel
                                delegate: RowLayout {
                                    required property string modelData
                                    Layout.fillWidth: true
                                    spacing: 8

                                    Label {
                                        Layout.fillWidth: true
                                        text: modelData
                                        color: root.theme.textPrimary
                                        font.pixelSize: 12
                                        elide: Text.ElideMiddle
                                    }

                                    Button {
                                        text: qsTr("Remove")
                                        Accessible.role: Accessible.Button
                                        Accessible.name: qsTr("Remove watched folder %1").arg(modelData)
                                        onClicked: root.player.removeMusicFolder(modelData)
                                    }
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                height: 1
                                color: root.theme.borderSubtle
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8

                                Label {
                                    Layout.fillWidth: true
                                    text: qsTr("Play a single local file without adding a folder")
                                    color: root.theme.textSecondary
                                    font.pixelSize: 12
                                    wrapMode: Text.Wrap
                                }

                                Button {
                                    text: qsTr("Open Audio File...")
                                    onClicked: {
                                        root.close()
                                        root.requestOpenFile()
                                    }
                                }
                            }
                        }
                    }
                }

                // Help section
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Label {
                        text: qsTr("Help")
                        color: root.theme.textPrimary
                        font.pixelSize: 14
                        font.weight: Font.DemiBold
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: helpRow.implicitHeight + 24
                        radius: 8
                        color: root.theme.bgSurfaceAlt
                        border.color: root.theme.borderSubtle
                        border.width: 1

                        RowLayout {
                            id: helpRow
                            anchors.fill: parent
                            anchors.margins: 12
                            spacing: 8

                            Label {
                                Layout.fillWidth: true
                                text: qsTr("View all keyboard shortcuts and touch gestures")
                                color: root.theme.textSecondary
                                font.pixelSize: 12
                                wrapMode: Text.Wrap
                            }

                            Button {
                                text: qsTr("Keyboard Shortcuts...")
                                onClicked: {
                                    root.close()
                                    root.requestOpenShortcuts()
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
