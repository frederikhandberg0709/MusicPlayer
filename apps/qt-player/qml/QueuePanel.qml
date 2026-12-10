import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: root

    required property var player
    required property var theme
    required property var queueState
    required property var formatTimeFn

    property int draggingQueueIndex: -1

    signal closeRequested()

    color: root.theme.bgSurface

    Accessible.role: Accessible.Pane
    Accessible.name: qsTr("Playback Queue panel")

    Rectangle {
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.left: parent.left
        width: 1
        color: root.theme.borderSubtle
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 14
        spacing: 10

        RowLayout {
            Layout.fillWidth: true
            spacing: 6

            Label {
                text: qsTr("Playback Queue")
                color: root.theme.textPrimary
                font.pixelSize: 16
                font.weight: Font.DemiBold
                Layout.fillWidth: true
            }

            Button {
                text: qsTr("Clear Up Next")
                enabled: (root.queueState.upNext || []).length > 0
                Accessible.role: Accessible.Button
                Accessible.name: qsTr("Clear Up Next queue")
                onClicked: player.clearQueue()
            }

            ToolButton {
                text: "×"
                implicitWidth: 28
                implicitHeight: 28
                Accessible.role: Accessible.Button
                Accessible.name: qsTr("Close playback queue panel")
                onClicked: root.closeRequested()
            }
        }

        // Now Playing summary
        Label {
            text: qsTr("Now Playing")
            color: root.theme.textSecondary
            font.pixelSize: 11
            font.weight: Font.DemiBold
        }

        Rectangle {
            Layout.fillWidth: true
            implicitHeight: 54
            radius: 8
            color: root.theme.bgRowSelected
            border.color: root.theme.borderAccent
            border.width: 1

            RowLayout {
                anchors.fill: parent
                anchors.margins: 8
                spacing: 8

                Rectangle {
                    Layout.preferredWidth: 36
                    Layout.preferredHeight: 36
                    radius: 5
                    color: root.theme.bgArtwork
                    clip: true

                    Image {
                        anchors.fill: parent
                        source: player.currentArtworkUrl || ""
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                        cache: true
                        visible: status === Image.Ready
                    }

                    Label {
                        anchors.centerIn: parent
                        visible: !player.currentArtworkUrl || player.currentArtworkUrl.length === 0
                        text: "♪"
                        color: root.theme.accentBright
                        font.pixelSize: 16
                        Accessible.ignored: true
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 1

                    Label {
                        Layout.fillWidth: true
                        text: player.hasTrack ? player.currentTitle : qsTr("Nothing Playing")
                        color: root.theme.textPrimary
                        font.pixelSize: 13
                        font.weight: Font.DemiBold
                        elide: Text.ElideRight
                    }

                    Label {
                        Layout.fillWidth: true
                        text: player.hasTrack ? player.currentArtist : qsTr("Pick any track to begin")
                        color: root.theme.textAccent
                        font.pixelSize: 11
                        elide: Text.ElideRight
                    }
                }
            }
        }

        // Interactive Up Next Queue
        RowLayout {
            Layout.fillWidth: true
            Label {
                text: qsTr("Up Next (%1)").arg((root.queueState.upNext || []).length)
                color: root.theme.textSecondary
                font.pixelSize: 11
                font.weight: Font.DemiBold
                Layout.fillWidth: true
            }
            Label {
                text: qsTr("Priority queue")
                color: root.theme.accentBright
                font.pixelSize: 11
            }
        }

        Label {
            visible: (root.queueState.upNext || []).length === 0
            Layout.fillWidth: true
            text: qsTr("Queue is empty. Use \"Next\" or \"+Q\" on any track to queue songs without changing your playlist.")
            color: root.theme.textMuted
            font.pixelSize: 12
            wrapMode: Text.Wrap
        }

        ListView {
            id: upNextList
            visible: (root.queueState.upNext || []).length > 0
            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(contentHeight, 240)
            clip: true
            spacing: 4
            model: root.queueState.upNext || []
            ScrollBar.vertical: ScrollBar {}

            delegate: Item {
                id: qRow
                required property int index
                required property var modelData
                width: ListView.view.width
                height: 48

                DropArea {
                    id: qDropArea
                    anchors.fill: parent
                    keys: ["queue-item"]
                    onDropped: function(drop) {
                        var fromIdx = root.draggingQueueIndex
                        var toIdx = qRow.index
                        root.draggingQueueIndex = -1
                        if (fromIdx >= 0 && fromIdx !== toIdx) {
                            player.reorderQueue(fromIdx, toIdx)
                        }
                        drop.acceptProposedAction()
                    }
                }

                Rectangle {
                    anchors.fill: parent
                    radius: 7
                    color: qMouse.containsMouse ? root.theme.bgRowHover : root.theme.bgSurfaceAlt
                    border.color: qDropArea.containsDrag ? root.theme.borderAccent : root.theme.borderSubtle
                    border.width: 1

                    Accessible.role: Accessible.ListItem
                    Accessible.name: qsTr("Queued track %1: %2 by %3").arg(qRow.index + 1).arg(modelData.title).arg(modelData.artist)

                    MouseArea {
                        id: qMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: player.playQueueIndex(qRow.index)
                    }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 6
                        anchors.rightMargin: 4
                        spacing: 6

                        Rectangle {
                            Layout.preferredWidth: 18
                            Layout.preferredHeight: 32
                            color: "transparent"

                            Label {
                                anchors.centerIn: parent
                                text: "⋮⋮"
                                color: root.theme.textMuted
                                font.pixelSize: 13
                                Accessible.ignored: true
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.OpenHandCursor
                                drag.target: qDragProxy
                                drag.axis: Drag.YAxis
                                onPressed: function(mouse) {
                                    root.draggingQueueIndex = qRow.index
                                    var pt = mapToItem(upNextList, mouse.x, mouse.y)
                                    qDragProxy.y = pt.y - 20
                                    qDragProxy.labelText = modelData.title
                                    qDragProxy.visible = true
                                }
                                onPositionChanged: function(mouse) {
                                    if (pressed) {
                                        var pt = mapToItem(upNextList, mouse.x, mouse.y)
                                        qDragProxy.y = pt.y - 20
                                    }
                                }
                                onReleased: {
                                    qDragProxy.Drag.drop()
                                    qDragProxy.visible = false
                                    root.draggingQueueIndex = -1
                                }
                            }
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 1

                            Label {
                                Layout.fillWidth: true
                                text: modelData.title
                                color: root.theme.textPrimary
                                font.pixelSize: 12
                                font.weight: Font.Medium
                                elide: Text.ElideRight
                            }

                            Label {
                                Layout.fillWidth: true
                                text: modelData.artist
                                color: root.theme.textSecondary
                                font.pixelSize: 11
                                elide: Text.ElideRight
                            }
                        }

                        ToolButton {
                            text: "↑"
                            enabled: qRow.index > 0
                            implicitWidth: 24
                            implicitHeight: 24
                            Accessible.role: Accessible.Button
                            Accessible.name: qsTr("Move %1 up in queue").arg(modelData.title)
                            onClicked: player.reorderQueue(qRow.index, qRow.index - 1)
                        }

                        ToolButton {
                            text: "↓"
                            enabled: qRow.index < (root.queueState.upNext || []).length - 1
                            implicitWidth: 24
                            implicitHeight: 24
                            Accessible.role: Accessible.Button
                            Accessible.name: qsTr("Move %1 down in queue").arg(modelData.title)
                            onClicked: player.reorderQueue(qRow.index, qRow.index + 1)
                        }

                        ToolButton {
                            text: "×"
                            implicitWidth: 24
                            implicitHeight: 24
                            Accessible.role: Accessible.Button
                            Accessible.name: qsTr("Remove %1 from queue").arg(modelData.title)
                            onClicked: player.removeFromQueue(qRow.index)
                        }
                    }
                }
            }

            Rectangle {
                id: qDragProxy
                property string labelText: ""
                visible: false
                width: upNextList.width
                height: 40
                radius: 7
                color: root.theme.accent
                border.color: root.theme.accentBright
                opacity: 0.9
                z: 100

                Drag.active: visible
                Drag.keys: ["queue-item"]
                Drag.hotSpot.x: width / 2
                Drag.hotSpot.y: height / 2

                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.left: parent.left
                    anchors.leftMargin: 12
                    anchors.right: parent.right
                    anchors.rightMargin: 12
                    text: "⋮⋮ " + qDragProxy.labelText
                    color: root.theme.textOnAccent
                    font.pixelSize: 12
                    elide: Text.ElideRight
                }
            }
        }

        // Next From Active Source (Playlist / Library)
        RowLayout {
            Layout.fillWidth: true
            Label {
                text: qsTr("Next From Source (%1)").arg((root.queueState.upcoming || []).length)
                color: root.theme.textSecondary
                font.pixelSize: 11
                font.weight: Font.DemiBold
                Layout.fillWidth: true
            }
            Label {
                text: qsTr("Shuffle: %1").arg(player.shuffleMode)
                color: root.theme.textMuted
                font.pixelSize: 11
            }
        }

        ListView {
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: 4
            model: root.queueState.upcoming || []
            ScrollBar.vertical: ScrollBar {}

            delegate: Rectangle {
                required property var modelData
                width: ListView.view.width
                height: 44
                radius: 6
                color: root.theme.bgSurfaceAlt
                border.color: root.theme.borderSubtle
                border.width: root.theme.isLight ? 1 : 0

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    spacing: 8

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 1

                        Label {
                            Layout.fillWidth: true
                            text: modelData.title
                            color: root.theme.textPrimary
                            font.pixelSize: 12
                            elide: Text.ElideRight
                        }

                        Label {
                            Layout.fillWidth: true
                            text: modelData.artist
                            color: root.theme.textMuted
                            font.pixelSize: 11
                            elide: Text.ElideRight
                        }
                    }

                    Label {
                        text: root.formatTimeFn(modelData.durationSecs)
                        color: root.theme.textMuted
                        font.pixelSize: 11
                        font.family: "monospace"
                    }
                }
            }
        }
    }
}
