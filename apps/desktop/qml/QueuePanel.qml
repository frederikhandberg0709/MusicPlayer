import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtQuick.Layouts
import Music.Player

Rectangle {
    id: root

    required property var player
    required property var theme
    required property var queueState
    required property var formatTimeFn


    signal closeRequested()
    signal addToPlaylistRequested(string trackId, string trackTitle)

    // Visual content of an Up Next row, shared by the list rows and the lifted copy
    // that follows the pointer while a row is being dragged.
    component QueueTrackRow: Rectangle {
        id: queueRow

        property var theme
        property var formatTimeFn
        property var track: ({})
        property bool highlighted: false
        property bool outlined: false
        property bool lifted: false

        radius: 7
        color: lifted ? theme.bgElevated : (highlighted ? theme.bgHover : "transparent")
        border.color: outlined ? theme.borderAccent : "transparent"
        border.width: 1

        Behavior on color { ColorAnimation { duration: 140 } }

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 12
            anchors.rightMargin: 4
            spacing: 6

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 1

                Label {
                    Layout.fillWidth: true
                    text: queueRow.track.title || ""
                    color: queueRow.theme.textPrimary
                    font.pixelSize: 12
                    font.weight: Font.Medium
                    elide: Text.ElideRight
                }

                Label {
                    Layout.fillWidth: true
                    text: queueRow.track.artist || ""
                    color: queueRow.theme.textSecondary
                    font.pixelSize: 11
                    elide: Text.ElideRight
                }
            }

            Label {
                visible: queueRow.track.durationSecs !== undefined
                text: queueRow.formatTimeFn && queueRow.track.durationSecs !== undefined ? queueRow.formatTimeFn(queueRow.track.durationSecs) : ""
                color: queueRow.theme.textMuted
                font.pixelSize: 11
                font.family: "monospace"
                Layout.rightMargin: 6
            }
        }
    }

    readonly property var upNextItems: queueState.upNext || []
    readonly property var upcomingItems: queueState.upcoming || []

    // One flat list: Up Next rows, the "Next From Source" divider, then the source rows.
    readonly property var rows: {
        var result = []
        for (var i = 0; i < upNextItems.length; i++)
            result.push({ kind: "track", section: 0, index: i, track: upNextItems[i] })
        result.push({ kind: "divider", section: -1, index: -1, track: null })
        for (var j = 0; j < upcomingItems.length; j++)
            result.push({ kind: "track", section: 1, index: j, track: upcomingItems[j] })
        return result
    }

    // What the list shows. Resetting the model recreates every row delegate, and the queue
    // changes on every skip, so: a hidden panel keeps no rows and builds them once when shown,
    // and a visible one applies the first change at once and then at most one per 250 ms while
    // the user skips through tracks, plus a final one when they stop.
    property var shownRows: []
    function syncShownRows() {
        var target = visible ? rows : []
        if (shownRows !== target)
            shownRows = target
    }
    onRowsChanged: {
        if (!rowsSettle.running)
            syncShownRows()
        rowsSettle.restart()
    }
    onVisibleChanged: syncShownRows()
    Component.onCompleted: syncShownRows()
    Timer {
        id: rowsSettle
        interval: 250
        onTriggered: root.syncShownRows()
    }

    // `from`/`to` are flat row indices (remove-then-insert). Whichever side of the divider
    // the row lands on is the section it moves to.
    function commitMove(from, to) {
        // `from`/`to` index the rows on screen; if those lag the queue (a skip in the last
        // 250 ms), they would point at the wrong tracks, so drop the move and catch up instead.
        if (shownRows !== rows) {
            syncShownRows()
            return
        }
        var divider = upNextItems.length
        var fromUpNext = from < divider
        var fromIndex = fromUpNext ? from : from - divider - 1
        // Where the divider sits once the dragged row has been taken out
        var dividerAfter = fromUpNext ? divider - 1 : divider
        var toUpNext = to <= dividerAfter
        var toIndex = toUpNext ? to : to - dividerAfter - 1
        player.moveQueueItem(fromUpNext ? 0 : 1, fromIndex, toUpNext ? 0 : 1, toIndex)
    }

    function openUpNextMenu(idx, track, sourceItem, x, y) {
        if (!track)
            return
        upNextContextMenu.contextIndex = idx
        upNextContextMenu.contextTrack = track
        upNextContextMenu.popup(sourceItem, x, y)
    }

    function openUpcomingMenu(idx, track, sourceItem, x, y) {
        if (!track)
            return
        upcomingContextMenu.contextIndex = idx
        upcomingContextMenu.contextTrack = track
        upcomingContextMenu.popup(sourceItem, x, y)
    }

    ActionMenu {
        id: upNextContextMenu
        theme: root.theme
        property int contextIndex: -1
        property var contextTrack: null
        headerTitle: contextTrack ? (contextTrack.title || "") : ""
        headerSubtitle: contextTrack ? (contextTrack.artist || "") : ""
        headerArtworkUrl: contextTrack ? (contextTrack.artworkUrl || "") : ""
        items: [
            {
                text: qsTr("Play Now"),
                enabled: upNextContextMenu.contextIndex >= 0,
                triggered: function() { player.playQueueIndex(upNextContextMenu.contextIndex) }
            },
            {
                text: qsTr("Add to Playlist..."),
                enabled: upNextContextMenu.contextTrack !== null,
                triggered: function() {
                    if (upNextContextMenu.contextTrack)
                        root.addToPlaylistRequested(upNextContextMenu.contextTrack.id, upNextContextMenu.contextTrack.title)
                }
            },
            { separator: true },
            {
                text: qsTr("Move Up"),
                enabled: upNextContextMenu.contextIndex > 0,
                triggered: function() {
                    var idx = upNextContextMenu.contextIndex
                    if (idx > 0)
                        player.reorderQueue(idx, idx - 1)
                }
            },
            {
                text: qsTr("Move Down"),
                enabled: upNextContextMenu.contextIndex >= 0 && upNextContextMenu.contextIndex < (root.queueState.upNext || []).length - 1,
                triggered: function() {
                    var idx = upNextContextMenu.contextIndex
                    if (idx >= 0 && idx < (root.queueState.upNext || []).length - 1)
                        player.reorderQueue(idx, idx + 1)
                }
            },
            { separator: true },
            {
                text: upNextContextMenu.revealInFileManagerText,
                enabled: upNextContextMenu.contextTrack !== null && !!upNextContextMenu.contextTrack.absolutePath,
                triggered: function() {
                    if (upNextContextMenu.contextTrack && upNextContextMenu.contextTrack.absolutePath)
                        player.revealInFileManager(upNextContextMenu.contextTrack.absolutePath)
                }
            },
            { separator: true },
            {
                text: qsTr("Remove from Queue"),
                enabled: upNextContextMenu.contextIndex >= 0,
                destructive: true,
                triggered: function() { player.removeFromQueue(upNextContextMenu.contextIndex) }
            }
        ]
    }

    ActionMenu {
        id: upcomingContextMenu
        theme: root.theme
        property int contextIndex: -1
        property var contextTrack: null
        headerTitle: contextTrack ? (contextTrack.title || "") : ""
        headerSubtitle: contextTrack ? (contextTrack.artist || "") : ""
        headerArtworkUrl: contextTrack ? (contextTrack.artworkUrl || "") : ""
        items: [
            {
                text: qsTr("Play Next"),
                enabled: upcomingContextMenu.contextTrack !== null,
                triggered: function() {
                    if (upcomingContextMenu.contextTrack)
                        player.playNext(upcomingContextMenu.contextTrack.id)
                }
            },
            {
                text: qsTr("Add to Up Next Queue"),
                enabled: upcomingContextMenu.contextTrack !== null,
                triggered: function() {
                    if (upcomingContextMenu.contextTrack)
                        player.addToQueue(upcomingContextMenu.contextTrack.id)
                }
            },
            {
                text: qsTr("Add to Playlist..."),
                enabled: upcomingContextMenu.contextTrack !== null,
                triggered: function() {
                    if (upcomingContextMenu.contextTrack)
                        root.addToPlaylistRequested(upcomingContextMenu.contextTrack.id, upcomingContextMenu.contextTrack.title)
                }
            },
            { separator: true },
            {
                text: upcomingContextMenu.revealInFileManagerText,
                enabled: upcomingContextMenu.contextTrack !== null && !!upcomingContextMenu.contextTrack.absolutePath,
                triggered: function() {
                    if (upcomingContextMenu.contextTrack && upcomingContextMenu.contextTrack.absolutePath)
                        player.revealInFileManager(upcomingContextMenu.contextTrack.absolutePath)
                }
            }
        ]
    }

    // Same frosted glass as the left sidebar so the ambient backdrop shows through
    color: root.theme.bgGlassSidebar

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

        // Everything below the title scrolls as one list: Now Playing and the Up Next
        // heading ride in the header, then the Up Next rows, a "Next From Source"
        // divider row and the upcoming source rows. Every row is the same height, so a
        // row can be dragged anywhere: the divider slides aside like any other row and
        // which side of it the row lands on decides its section.
        ListView {
            id: queueList
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: 4
            cacheBuffer: 960
            model: root.shownRows
            boundsBehavior: Flickable.StopAtBounds
            rebound: Transition { NumberAnimation { properties: "x,y"; duration: 420; easing.type: Easing.OutQuint } }
            Component.onCompleted: ScrollPhysics.installOverscrollFilter(queueList)
            ScrollBar.vertical: OverlayScrollBar {
                policy: queueList.contentHeight + queueList.topMargin + queueList.bottomMargin > queueList.height + 0.5
                    ? ScrollBar.AsNeeded
                    : ScrollBar.AlwaysOff
            }

            ListReorder {
                id: queueReorder
                view: queueList
                ghost: queueDragGhost
                rowHeight: 48
                onMoveRequested: function(from, to) { root.commitMove(from, to) }
            }

            header: ColumnLayout {
                width: ListView.view.width
                spacing: 10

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
                    color: root.theme.navSelected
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

                RowLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: 4
                    Label {
                        text: qsTr("Up Next (%1)").arg(root.upNextItems.length)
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

                // Spacer: the column's spacing above it becomes the gap before the first row
                Item { Layout.preferredHeight: 0 }
            }

            // Breathing room below the last row
            footer: Item {
                width: ListView.view.width
                height: 12
            }

            delegate: Item {
                id: qRow
                required property int index
                required property var modelData
                width: ListView.view.width
                height: queueReorder.rowHeight

                readonly property bool isDivider: modelData.kind === "divider"
                readonly property bool isUpNext: modelData.section === 0
                readonly property bool isDragging: queueReorder.from === index
                readonly property bool isContextTarget: !isDivider && (isUpNext
                    ? upNextContextMenu.opened && upNextContextMenu.contextIndex === modelData.index
                    : upcomingContextMenu.opened && upcomingContextMenu.contextIndex === modelData.index)
                readonly property int slotShift: queueReorder.shiftFor(index)

                function openMenu(sourceItem, x, y) {
                    if (isUpNext)
                        root.openUpNextMenu(modelData.index, modelData.track, sourceItem, x, y)
                    else
                        root.openUpcomingMenu(modelData.index, modelData.track, sourceItem, x, y)
                }

                MouseArea {
                    id: qMouse
                    anchors.fill: parent
                    enabled: !qRow.isDivider
                    hoverEnabled: true
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    cursorShape: qRow.isDragging ? Qt.ClosedHandCursor
                               : qRow.isUpNext ? Qt.PointingHandCursor
                               : Qt.OpenHandCursor

                    property real pressY: 0
                    property bool canDrag: false
                    property bool dragged: false

                    onPressed: function(mouse) {
                        pressY = mouse.y
                        dragged = false
                        // Mouse drags move the row; touch drags keep scrolling the list (0 == Qt::MouseEventNotSynthesized).
                        canDrag = mouse.button === Qt.LeftButton && !queueReorder.active
                            && (mouse.source === undefined || mouse.source === 0)
                        preventStealing = canDrag
                    }
                    onPositionChanged: function(mouse) {
                        if (!pressed || !canDrag)
                            return
                        var pointerY = mapToItem(queueList, mouse.x, mouse.y).y
                        if (dragged) {
                            queueReorder.move(pointerY)
                        } else if (Math.abs(mouse.y - pressY) >= Qt.styleHints.startDragDistance) {
                            dragged = true
                            queueReorder.begin(qRow.index, qRow.modelData.track, qRow, pressY, pointerY)
                        }
                    }
                    onReleased: if (dragged) queueReorder.end(true)
                    onCanceled: if (dragged) queueReorder.end(false)
                    onClicked: function(mouse) {
                        if (dragged)
                            return
                        if (mouse.button === Qt.RightButton)
                            qRow.openMenu(qMouse, mouse.x, mouse.y)
                        else if (qRow.isUpNext)
                            player.playQueueIndex(qRow.modelData.index)
                    }
                }

                TapHandler {
                    enabled: !qRow.isDivider
                    acceptedDevices: PointerDevice.TouchScreen
                    gesturePolicy: TapHandler.DragThreshold
                    grabPermissions: PointerHandler.ApprovesTakeOverByAnything
                    longPressThreshold: 0.5
                    onLongPressed: {
                        if (!qMouse.dragged) {
                            qRow.openMenu(qMouse, point.position.x, point.position.y)
                        }
                    }
                }

                Item {
                    width: parent.width
                    height: parent.height
                    y: qRow.slotShift * queueReorder.rowStride
                    Behavior on y { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                    visible: !qRow.isDragging

                    // Section heading for the source tracks, sitting at the bottom of its slot
                    RowLayout {
                        visible: qRow.isDivider
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: 6

                        Label {
                            text: qsTr("Next From Source (%1)").arg(root.upcomingItems.length)
                            color: root.theme.textSecondary
                            font.pixelSize: 11
                            font.weight: Font.DemiBold
                            Layout.fillWidth: true
                            Accessible.role: Accessible.Heading
                        }
                        Label {
                            text: qsTr("Shuffle: %1").arg(player.shuffleMode)
                            color: root.theme.textMuted
                            font.pixelSize: 11
                        }
                    }

                    QueueTrackRow {
                        visible: !qRow.isDivider
                        anchors.fill: parent
                        theme: root.theme
                        formatTimeFn: root.formatTimeFn
                        track: qRow.modelData.track || ({})
                        highlighted: (qMouse.containsMouse && !queueReorder.active) || qRow.isContextTarget
                        outlined: qRow.isContextTarget

                        Accessible.role: Accessible.ListItem
                        Accessible.name: qRow.isDivider ? ""
                            : (qRow.isUpNext ? qsTr("Queued track %1: %2 by %3") : qsTr("Upcoming track %1: %2 by %3"))
                                .arg(qRow.modelData.index + 1).arg(qRow.modelData.track.title).arg(qRow.modelData.track.artist)
                    }
                }
            }

            // The dragged row, lifted above the list while it follows the pointer.
            QueueTrackRow {
                id: queueDragGhost
                visible: queueReorder.active
                width: queueList.width
                height: queueReorder.rowHeight
                z: 100
                theme: root.theme
                formatTimeFn: root.formatTimeFn
                track: queueReorder.item || ({})
                lifted: queueReorder.lifted
                outlined: true

                layer.enabled: visible
                layer.effect: MultiEffect {
                    shadowEnabled: true
                    shadowColor: root.theme.modalShadow
                    shadowBlur: 0.9
                    blurMax: 32
                    shadowOpacity: queueDragGhost.lifted ? 0.9 : 0.0
                    shadowVerticalOffset: queueDragGhost.lifted ? 6 : 0
                    autoPaddingEnabled: true
                    Behavior on shadowOpacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                    Behavior on shadowVerticalOffset { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                }
            }
        }
    }
}
