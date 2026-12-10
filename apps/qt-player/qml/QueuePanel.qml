import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: root

    required property var player
    required property var queueState
    required property var formatTimeFn

    property int draggingQueueIndex: -1

    signal closeRequested()

    color: "#171920"

    Rectangle {
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.left: parent.left
        width: 1
        color: "#262A36"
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
                color: "#F9FAFB"
                font.pixelSize: 16
                font.weight: Font.DemiBold
                Layout.fillWidth: true
            }

            Button {
                text: qsTr("Clear Up Next")
                enabled: (root.queueState.upNext || []).length > 0
                onClicked: player.clearQueue()
            }

            ToolButton {
                text: "×"
                implicitWidth: 28
                implicitHeight: 28
                onClicked: root.closeRequested()
            }
        }

        // Now Playing summary
        Label {
            text: qsTr("Now Playing")
            color: "#9CA3AF"
            font.pixelSize: 11
            font.weight: Font.DemiBold
        }

        Rectangle {
            Layout.fillWidth: true
            implicitHeight: 54
            radius: 8
            color: "#1E293B"
            border.color: "#3B82F6"
            border.width: 1

            RowLayout {
                anchors.fill: parent
                anchors.margins: 8
                spacing: 8

                Rectangle {
                    Layout.preferredWidth: 36
                    Layout.preferredHeight: 36
                    radius: 5
                    color: "#252936"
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
                        color: "#60A5FA"
                        font.pixelSize: 16
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 1

                    Label {
                        Layout.fillWidth: true
                        text: player.hasTrack ? player.currentTitle : qsTr("Nothing Playing")
                        color: "#F9FAFB"
                        font.pixelSize: 13
                        font.weight: Font.DemiBold
                        elide: Text.ElideRight
                    }

                    Label {
                        Layout.fillWidth: true
                        text: player.hasTrack ? player.currentArtist : qsTr("Pick any track to begin")
                        color: "#93C5FD"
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
                color: "#9CA3AF"
                font.pixelSize: 11
                font.weight: Font.DemiBold
                Layout.fillWidth: true
            }
            Label {
                text: qsTr("Priority queue")
                color: "#60A5FA"
                font.pixelSize: 11
            }
        }

        Label {
            visible: (root.queueState.upNext || []).length === 0
            Layout.fillWidth: true
            text: qsTr("Queue is empty. Use \"Next\" or \"+Q\" on any track to queue songs without changing your playlist.")
            color: "#6B7280"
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
                    color: qMouse.containsMouse ? "#1E222E" : "#15171E"
                    border.color: qDropArea.containsDrag ? "#3B82F6" : "#232736"
                    border.width: 1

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
                                color: "#6B7280"
                                font.pixelSize: 13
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
                                color: "#F9FAFB"
                                font.pixelSize: 12
                                font.weight: Font.Medium
                                elide: Text.ElideRight
                            }

                            Label {
                                Layout.fillWidth: true
                                text: modelData.artist
                                color: "#9CA3AF"
                                font.pixelSize: 11
                                elide: Text.ElideRight
                            }
                        }

                        ToolButton {
                            text: "↑"
                            enabled: qRow.index > 0
                            implicitWidth: 24
                            implicitHeight: 24
                            onClicked: player.reorderQueue(qRow.index, qRow.index - 1)
                        }

                        ToolButton {
                            text: "↓"
                            enabled: qRow.index < (root.queueState.upNext || []).length - 1
                            implicitWidth: 24
                            implicitHeight: 24
                            onClicked: player.reorderQueue(qRow.index, qRow.index + 1)
                        }

                        ToolButton {
                            text: "×"
                            implicitWidth: 24
                            implicitHeight: 24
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
                color: "#1E3A8A"
                border.color: "#60A5FA"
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
                    color: "#F9FAFB"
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
                color: "#9CA3AF"
                font.pixelSize: 11
                font.weight: Font.DemiBold
                Layout.fillWidth: true
            }
            Label {
                text: qsTr("Shuffle: %1").arg(player.shuffleMode)
                color: "#6B7280"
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
                color: "#15171E"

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
                            color: "#D1D5DB"
                            font.pixelSize: 12
                            elide: Text.ElideRight
                        }

                        Label {
                            Layout.fillWidth: true
                            text: modelData.artist
                            color: "#6B7280"
                            font.pixelSize: 11
                            elide: Text.ElideRight
                        }
                    }

                    Label {
                        text: root.formatTimeFn(modelData.durationSecs)
                        color: "#6B7280"
                        font.pixelSize: 11
                        font.family: "monospace"
                    }
                }
            }
        }
    }
}
