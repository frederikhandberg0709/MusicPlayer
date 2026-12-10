import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Music.Player

ApplicationWindow {
    id: window
    width: 1080
    height: 720
    minimumWidth: 360
    minimumHeight: 560
    visible: true
    title: qsTr("MusicPlayer")
    color: "#111216"

    readonly property bool isCompact: width < 700
    property int activeTab: 0
    readonly property var navItems: [
        { label: qsTr("Library") },
        { label: qsTr("Playlists") },
        { label: qsTr("Search") },
        { label: qsTr("Equalizer") }
    ]

    PlayerController {
        id: player
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            // Desktop sidebar
            Rectangle {
                visible: !window.isCompact
                Layout.preferredWidth: 220
                Layout.fillHeight: true
                color: "#171920"

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 16
                    spacing: 8

                    Label {
                        text: qsTr("MusicPlayer")
                        color: "#F3F4F6"
                        font.pixelSize: 18
                        font.weight: Font.DemiBold
                        Layout.bottomMargin: 12
                    }

                    Repeater {
                        model: window.navItems
                        delegate: ItemDelegate {
                            required property int index
                            required property var modelData
                            Layout.fillWidth: true
                            text: modelData.label
                            highlighted: window.activeTab === index
                            onClicked: window.activeTab = index
                        }
                    }

                    Item { Layout.fillHeight: true }

                    Label {
                        text: qsTr("EQ: %1").arg(player.activeEqPreset)
                        color: "#9CA3AF"
                        font.pixelSize: 12
                    }
                }
            }

            // Main content area
            Rectangle {
                Layout.fillWidth: true
                Layout.fillHeight: true
                color: "#111216"

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 24
                    spacing: 16

                    Label {
                        text: window.navItems[window.activeTab].label
                        color: "#F9FAFB"
                        font.pixelSize: 24
                        font.weight: Font.DemiBold
                    }

                    Label {
                        visible: window.activeTab !== 3
                        text: qsTr("Offline local music library powered by Rust + Qt Quick (CXX-Qt).")
                        color: "#9CA3AF"
                        wrapMode: Text.Wrap
                        Layout.fillWidth: true
                    }

                    // Quick EQ preset selector on the Equalizer tab
                    Flow {
                        visible: window.activeTab === 3
                        Layout.fillWidth: true
                        spacing: 8

                        Repeater {
                            model: player.eqPresetNames()
                            delegate: Button {
                                required property string modelData
                                text: modelData
                                highlighted: player.activeEqPreset === modelData
                                onClicked: player.selectEqPreset(modelData)
                            }
                        }
                    }

                    Item { Layout.fillHeight: true }
                }
            }
        }

        // Now Playing bar (adapts for desktop & mobile)
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: window.isCompact ? 68 : 80
            color: "#1B1E27"

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 16
                anchors.rightMargin: 16
                spacing: 12

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2

                    Label {
                        text: player.currentTitle
                        color: "#F9FAFB"
                        font.pixelSize: 14
                        font.weight: Font.Medium
                        elide: Text.ElideRight
                        Layout.fillWidth: true
                    }

                    Label {
                        text: player.currentArtist
                        color: "#9CA3AF"
                        font.pixelSize: 12
                        elide: Text.ElideRight
                        Layout.fillWidth: true
                    }
                }

                Button {
                    visible: !window.isCompact
                    text: qsTr("Shuffle: %1").arg(player.shuffleMode)
                    onClicked: player.cycleShuffleMode()
                }

                Button {
                    text: player.playing ? qsTr("Pause") : qsTr("Play")
                    highlighted: true
                    onClicked: player.togglePlayback()
                }
            }
        }

        // Mobile bottom navigation bar
        Rectangle {
            visible: window.isCompact
            Layout.fillWidth: true
            Layout.preferredHeight: 56
            color: "#14161C"

            RowLayout {
                anchors.fill: parent
                spacing: 0

                Repeater {
                    model: window.navItems
                    delegate: ToolButton {
                        required property int index
                        required property var modelData
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        text: modelData.label
                        highlighted: window.activeTab === index
                        onClicked: window.activeTab = index
                    }
                }
            }
        }
    }
}
