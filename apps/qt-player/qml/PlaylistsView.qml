import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Music.Player

Item {
    id: root

    required property var player
    required property var theme
    required property bool isCompact
    required property var playlistsModel
    required property var songsModel
    required property var formatTimeFn

    property string selectedPlaylistId: ""
    property var selectedPlaylistTracks: []
    property int draggingTrackIndex: -1

    signal requestRefreshPlaylists()
    signal requestImportM3u()
    signal requestExportM3u(string playlistId, string playlistName)

    function selectedPlaylistObj() {
        for (var i = 0; i < playlistsModel.length; i++) {
            if (playlistsModel[i].id === selectedPlaylistId)
                return playlistsModel[i]
        }
        return null
    }

    function refreshSelectedTracks() {
        if (!selectedPlaylistId || selectedPlaylistId.length === 0) {
            if (playlistsModel.length > 0) {
                selectedPlaylistId = playlistsModel[0].id
            } else {
                selectedPlaylistTracks = []
                return
            }
        }
        // Verify selected playlist still exists
        if (!selectedPlaylistObj()) {
            if (playlistsModel.length > 0) {
                selectedPlaylistId = playlistsModel[0].id
            } else {
                selectedPlaylistId = ""
                selectedPlaylistTracks = []
                return
            }
        }
        try {
            selectedPlaylistTracks = JSON.parse(player.playlistTracksJson(selectedPlaylistId))
        } catch (err) {
            selectedPlaylistTracks = []
        }
    }

    function selectPlaylist(playlistId) {
        selectedPlaylistId = playlistId
        refreshSelectedTracks()
    }

    onPlaylistsModelChanged: refreshSelectedTracks()
    onSelectedPlaylistIdChanged: refreshSelectedTracks()

    function openPlaylistContextMenu(playlistObj, sourceItem, x, y) {
        if (!playlistObj)
            return
        playlistContextMenu.contextPlaylist = playlistObj
        playlistContextMenu.popup(sourceItem, x, y)
    }

    function openTrackContextMenu(idx, track, sourceItem, x, y) {
        if (!track)
            return
        trackContextMenu.contextIndex = idx
        trackContextMenu.contextTrack = track
        trackContextMenu.popup(sourceItem, x, y)
    }

    Menu {
        id: playlistContextMenu
        popupType: Popup.Native
        property var contextPlaylist: null

        // Keep the context values after closing: native (macOS) menus emit `closed`
        // before `triggered`, so resetting them here would make the action see stale -1/null.

        MenuItem {
            text: qsTr("Play")
            enabled: playlistContextMenu.contextPlaylist !== null && playlistContextMenu.contextPlaylist.trackCount > 0
            onTriggered: {
                if (playlistContextMenu.contextPlaylist)
                    player.playPlaylist(playlistContextMenu.contextPlaylist.id, 0, false)
            }
        }

        MenuItem {
            text: qsTr("Shuffle Play")
            enabled: playlistContextMenu.contextPlaylist !== null && playlistContextMenu.contextPlaylist.trackCount > 0
            onTriggered: {
                if (playlistContextMenu.contextPlaylist)
                    player.playPlaylist(playlistContextMenu.contextPlaylist.id, -1, true)
            }
        }

        MenuSeparator {}

        MenuItem {
            text: qsTr("Rename...")
            enabled: playlistContextMenu.contextPlaylist !== null
            onTriggered: {
                if (playlistContextMenu.contextPlaylist) {
                    root.selectPlaylist(playlistContextMenu.contextPlaylist.id)
                    renameDialog.open()
                }
            }
        }

        MenuItem {
            text: qsTr("Export M3U8...")
            enabled: playlistContextMenu.contextPlaylist !== null
            onTriggered: {
                if (playlistContextMenu.contextPlaylist) {
                    root.requestExportM3u(playlistContextMenu.contextPlaylist.id, playlistContextMenu.contextPlaylist.name)
                }
            }
        }

        MenuSeparator {}

        MenuItem {
            text: qsTr("Delete...")
            enabled: playlistContextMenu.contextPlaylist !== null
            onTriggered: {
                if (playlistContextMenu.contextPlaylist) {
                    root.selectPlaylist(playlistContextMenu.contextPlaylist.id)
                    deleteDialog.open()
                }
            }
        }
    }

    Menu {
        id: trackContextMenu
        popupType: Popup.Native
        property int contextIndex: -1
        property var contextTrack: null

        // Keep the context values after closing: native (macOS) menus emit `closed`
        // before `triggered`, so resetting them here would make the action see stale -1/null.

        MenuItem {
            text: qsTr("Play")
            enabled: trackContextMenu.contextTrack !== null && !trackContextMenu.contextTrack.missing
            onTriggered: {
                if (trackContextMenu.contextIndex >= 0)
                    player.playPlaylist(root.selectedPlaylistId, trackContextMenu.contextIndex, false)
            }
        }

        MenuSeparator {}

        MenuItem {
            text: qsTr("Play Next")
            enabled: trackContextMenu.contextTrack !== null && !trackContextMenu.contextTrack.missing
            onTriggered: {
                if (trackContextMenu.contextTrack)
                    player.playNext(trackContextMenu.contextTrack.id)
            }
        }

        MenuItem {
            text: qsTr("Add to Up Next Queue")
            enabled: trackContextMenu.contextTrack !== null && !trackContextMenu.contextTrack.missing
            onTriggered: {
                if (trackContextMenu.contextTrack)
                    player.addToQueue(trackContextMenu.contextTrack.id)
            }
        }

        MenuSeparator {}

        MenuItem {
            text: qsTr("Move Up")
            enabled: trackContextMenu.contextIndex > 0
            onTriggered: {
                var idx = trackContextMenu.contextIndex
                if (idx > 0) {
                    player.reorderPlaylistTrack(root.selectedPlaylistId, idx, idx - 1)
                    root.refreshSelectedTracks()
                }
            }
        }

        MenuItem {
            text: qsTr("Move Down")
            enabled: trackContextMenu.contextIndex >= 0 && trackContextMenu.contextIndex < root.selectedPlaylistTracks.length - 1
            onTriggered: {
                var idx = trackContextMenu.contextIndex
                if (idx >= 0 && idx < root.selectedPlaylistTracks.length - 1) {
                    player.reorderPlaylistTrack(root.selectedPlaylistId, idx, idx + 1)
                    root.refreshSelectedTracks()
                }
            }
        }

        MenuSeparator {}

        MenuItem {
            text: qsTr("Remove from Playlist")
            enabled: trackContextMenu.contextIndex >= 0
            onTriggered: {
                if (trackContextMenu.contextIndex >= 0) {
                    player.removeTrackFromPlaylist(root.selectedPlaylistId, trackContextMenu.contextIndex)
                    root.refreshSelectedTracks()
                    root.requestRefreshPlaylists()
                }
            }
        }
    }

    // Create Playlist Dialog
    Dialog {
        id: createDialog
        title: qsTr("New Virtual Playlist")
        modal: true
        anchors.centerIn: Overlay.overlay
        standardButtons: Dialog.Ok | Dialog.Cancel
        width: Math.min(parent ? parent.width - 32 : 360, 380)

        onOpened: {
            newPlaylistNameField.text = ""
            newPlaylistNameField.forceActiveFocus()
        }

        onAccepted: {
            var trimmed = newPlaylistNameField.text.trim()
            if (trimmed.length > 0) {
                var newId = player.createPlaylist(trimmed)
                if (newId && newId.length > 0) {
                    root.selectedPlaylistId = newId
                }
                root.requestRefreshPlaylists()
            }
        }

        ColumnLayout {
            width: parent.width
            spacing: 8

            Label {
                text: qsTr("Playlists store lightweight virtual references — no audio files are copied.")
                color: root.theme.textSecondary
                font.pixelSize: 12
                wrapMode: Text.Wrap
                Layout.fillWidth: true
            }

            TextField {
                id: newPlaylistNameField
                Layout.fillWidth: true
                placeholderText: qsTr("Playlist name (e.g. Late Night FLAC)")
                onAccepted: createDialog.accept()
            }
        }
    }

    // Rename Playlist Dialog
    Dialog {
        id: renameDialog
        title: qsTr("Rename Playlist")
        modal: true
        anchors.centerIn: Overlay.overlay
        standardButtons: Dialog.Ok | Dialog.Cancel
        width: Math.min(parent ? parent.width - 32 : 360, 380)

        onOpened: {
            var pl = root.selectedPlaylistObj()
            renameField.text = pl ? pl.name : ""
            renameField.selectAll()
            renameField.forceActiveFocus()
        }

        onAccepted: {
            var trimmed = renameField.text.trim()
            if (trimmed.length > 0 && root.selectedPlaylistId.length > 0) {
                player.renamePlaylist(root.selectedPlaylistId, trimmed)
                root.requestRefreshPlaylists()
            }
        }

        TextField {
            id: renameField
            width: parent.width
            placeholderText: qsTr("New playlist name")
            onAccepted: renameDialog.accept()
        }
    }

    // Delete Playlist Confirmation Dialog
    Dialog {
        id: deleteDialog
        title: qsTr("Delete Virtual Playlist?")
        modal: true
        anchors.centerIn: Overlay.overlay
        standardButtons: Dialog.Yes | Dialog.Cancel
        width: Math.min(parent ? parent.width - 32 : 360, 380)

        onAccepted: {
            if (root.selectedPlaylistId.length > 0) {
                player.deletePlaylist(root.selectedPlaylistId)
                root.selectedPlaylistId = ""
                root.requestRefreshPlaylists()
            }
        }

        Label {
            width: parent.width
            text: {
                var pl = root.selectedPlaylistObj()
                return qsTr("Delete \"%1\"? Your audio files on disk will not be touched.")
                    .arg(pl ? pl.name : "")
            }
            color: root.theme.textPrimary
            wrapMode: Text.Wrap
        }
    }

    // Add Songs Picker Dialog
    Dialog {
        id: addSongsDialog
        title: qsTr("Add Songs to Playlist")
        modal: true
        anchors.centerIn: Overlay.overlay
        standardButtons: Dialog.Close
        width: Math.min(parent ? parent.width - 32 : 520, 560)
        height: Math.min(parent ? parent.height - 80 : 480, 520)

        property string filterText: ""
        property var filteredSongs: []

        function updateFiltered() {
            var q = filterText.trim().toLowerCase()
            var out = []
            for (var i = 0; i < root.songsModel.length; i++) {
                var s = root.songsModel[i]
                if (q.length === 0
                    || s.title.toLowerCase().indexOf(q) >= 0
                    || s.artist.toLowerCase().indexOf(q) >= 0
                    || s.album.toLowerCase().indexOf(q) >= 0) {
                    out.push(s)
                }
            }
            filteredSongs = out
        }

        onOpened: {
            addSongSearchField.text = ""
            filterText = ""
            updateFiltered()
            addSongSearchField.forceActiveFocus()
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: 10

            TextField {
                id: addSongSearchField
                Layout.fillWidth: true
                placeholderText: qsTr("Filter library songs...")
                onTextChanged: {
                    addSongsDialog.filterText = text
                    addSongsDialog.updateFiltered()
                }
            }

            ListView {
                id: addSongsList
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                spacing: 4
                model: addSongsDialog.filteredSongs
                boundsBehavior: Flickable.StopAtBounds
                Component.onCompleted: ScrollPhysics.installOverscrollFilter(addSongsList)
                ScrollBar.vertical: OverlayScrollBar {
                    policy: addSongsList.contentHeight + addSongsList.topMargin + addSongsList.bottomMargin > addSongsList.height + 0.5
                        ? ScrollBar.AsNeeded
                        : ScrollBar.AlwaysOff
                }

                delegate: Rectangle {
                    required property var modelData
                    width: ListView.view.width
                    height: 48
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
                                font.pixelSize: 13
                                elide: Text.ElideRight
                            }

                            Label {
                                Layout.fillWidth: true
                                text: qsTr("%1 • %2").arg(modelData.artist).arg(modelData.album)
                                color: root.theme.textSecondary
                                font.pixelSize: 11
                                elide: Text.ElideRight
                            }
                        }

                        Button {
                            text: qsTr("+ Add")
                            Accessible.role: Accessible.Button
                            Accessible.name: qsTr("Add %1 to playlist").arg(modelData.title)
                            onClicked: {
                                player.addTrackToPlaylist(root.selectedPlaylistId, modelData.id)
                                root.refreshSelectedTracks()
                                root.requestRefreshPlaylists()
                            }
                        }
                    }
                }
            }
        }
    }

    // Adaptive split layout (row on desktop, column on compact mobile)
    GridLayout {
        anchors.fill: parent
        columns: root.isCompact ? 1 : 2
        columnSpacing: 16
        rowSpacing: 12

        // Playlist sidebar/list
        Rectangle {
            Layout.preferredWidth: root.isCompact ? -1 : 260
            Layout.fillWidth: root.isCompact
            Layout.preferredHeight: root.isCompact ? 190 : -1
            Layout.fillHeight: !root.isCompact
            radius: 10
            color: root.theme.bgSurface
            border.color: root.theme.borderSubtle
            border.width: 1

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 12
                spacing: 8

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 6

                    Label {
                        text: qsTr("Playlists (%1)").arg(root.playlistsModel.length)
                        color: root.theme.textPrimary
                        font.pixelSize: 14
                        font.weight: Font.DemiBold
                        Layout.fillWidth: true
                    }

                    Button {
                        text: qsTr("+ New")
                        highlighted: true
                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("Create new virtual playlist")
                        onClicked: createDialog.open()
                    }
                }

                Button {
                    Layout.fillWidth: true
                    text: qsTr("Import .m3u / .m3u8...")
                    Accessible.role: Accessible.Button
                    Accessible.name: qsTr("Import M3U or M3U8 playlist file")
                    onClicked: root.requestImportM3u()
                }

                Label {
                    visible: root.playlistsModel.length === 0
                    Layout.fillWidth: true
                    text: qsTr("No playlists yet. Create one or import an M3U/M3U8 playlist.")
                    color: root.theme.textSecondary
                    font.pixelSize: 12
                    wrapMode: Text.Wrap
                }

                ListView {
                    id: playlistsList
                    visible: root.playlistsModel.length > 0
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    spacing: 4
                    model: root.playlistsModel
                    boundsBehavior: Flickable.StopAtBounds
                    Component.onCompleted: ScrollPhysics.installOverscrollFilter(playlistsList)
                    ScrollBar.vertical: OverlayScrollBar {
                        policy: playlistsList.contentHeight + playlistsList.topMargin + playlistsList.bottomMargin > playlistsList.height + 0.5
                            ? ScrollBar.AsNeeded
                            : ScrollBar.AlwaysOff
                    }

                    delegate: Rectangle {
                        required property var modelData
                        width: ListView.view.width
                        height: 52
                        radius: 8
                        readonly property bool isSelected: modelData.id === root.selectedPlaylistId
                        readonly property bool isContextTarget: playlistContextMenu.opened && playlistContextMenu.contextPlaylist && playlistContextMenu.contextPlaylist.id === modelData.id
                        color: isSelected ? root.theme.bgRowSelected : ((plMouse.containsMouse || isContextTarget) ? root.theme.bgRowHover : root.theme.bgSurfaceAlt)
                        border.color: (isSelected || isContextTarget) ? root.theme.borderAccent : "transparent"
                        border.width: 1

                        Accessible.role: Accessible.ListItem
                        Accessible.name: qsTr("Playlist %1, %2 tracks").arg(modelData.name).arg(modelData.trackCount)

                        MouseArea {
                            id: plMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            acceptedButtons: Qt.LeftButton | Qt.RightButton
                            cursorShape: Qt.PointingHandCursor
                            onClicked: function(mouse) {
                                if (mouse.button === Qt.RightButton) {
                                    root.openPlaylistContextMenu(modelData, plMouse, mouse.x, mouse.y)
                                } else {
                                    root.selectPlaylist(modelData.id)
                                }
                            }
                            onPressAndHold: function(mouse) {
                                root.openPlaylistContextMenu(modelData, plMouse, mouse.x, mouse.y)
                            }
                        }

                        ColumnLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 10
                            anchors.rightMargin: 10
                            anchors.topMargin: 6
                            anchors.bottomMargin: 6
                            spacing: 2

                            Label {
                                Layout.fillWidth: true
                                text: modelData.name
                                color: isSelected ? root.theme.textAccent : root.theme.textPrimary
                                font.pixelSize: 13
                                font.weight: Font.DemiBold
                                elide: Text.ElideRight
                            }

                            Label {
                                Layout.fillWidth: true
                                text: modelData.missingCount > 0
                                      ? qsTr("%1 tracks • %2 • %3 missing")
                                            .arg(modelData.trackCount)
                                            .arg(root.formatTimeFn(modelData.totalDurationSecs))
                                            .arg(modelData.missingCount)
                                      : qsTr("%1 tracks • %2")
                                            .arg(modelData.trackCount)
                                            .arg(root.formatTimeFn(modelData.totalDurationSecs))
                                color: modelData.missingCount > 0 ? root.theme.warningText : root.theme.textSecondary
                                font.pixelSize: 11
                                elide: Text.ElideRight
                            }
                        }
                    }
                }
            }
        }

        // Selected playlist detail & drag-and-drop track list
        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            radius: 10
            color: root.theme.bgSurface
            border.color: root.theme.borderSubtle
            border.width: 1

            readonly property var activePlaylist: root.selectedPlaylistObj()

            // Empty state when no playlist selected
            ColumnLayout {
                visible: !parent.activePlaylist
                anchors.centerIn: parent
                width: Math.min(parent.width - 48, 420)
                spacing: 10

                Label {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: qsTr("Virtual Playlists")
                    color: root.theme.textPrimary
                    font.pixelSize: 18
                    font.weight: Font.DemiBold
                }

                Label {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: qsTr("Create a playlist or import an .m3u/.m3u8 file. Tracks stay in place with zero file duplication and automatically relink when moved between watched folders.")
                    color: root.theme.textSecondary
                    font.pixelSize: 13
                    wrapMode: Text.Wrap
                }

                RowLayout {
                    Layout.alignment: Qt.AlignHCenter
                    spacing: 8

                    Button {
                        text: qsTr("Create Playlist")
                        highlighted: true
                        onClicked: createDialog.open()
                    }

                    Button {
                        text: qsTr("Import M3U8...")
                        onClicked: root.requestImportM3u()
                    }
                }
            }

            // Active playlist content
            ColumnLayout {
                visible: parent.activePlaylist !== null
                anchors.fill: parent
                anchors.margins: 14
                spacing: 10

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 10

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2

                        Label {
                            Layout.fillWidth: true
                            text: parent.parent.parent.activePlaylist ? parent.parent.parent.activePlaylist.name : ""
                            color: root.theme.textPrimary
                            font.pixelSize: 20
                            font.weight: Font.DemiBold
                            elide: Text.ElideRight
                        }

                        Label {
                            Layout.fillWidth: true
                            text: {
                                var pl = parent.parent.parent.activePlaylist
                                if (!pl) return ""
                                return qsTr("%1 tracks • %2 • Drag rows to reorder")
                                    .arg(pl.trackCount)
                                    .arg(root.formatTimeFn(pl.totalDurationSecs))
                            }
                            color: root.theme.textSecondary
                            font.pixelSize: 12
                        }
                    }
                }

                Flow {
                    Layout.fillWidth: true
                    spacing: 8

                    Button {
                        text: qsTr("Play All")
                        highlighted: true
                        enabled: root.selectedPlaylistTracks.length > 0
                        onClicked: player.playPlaylist(root.selectedPlaylistId, 0, false)
                    }

                    Button {
                        text: qsTr("Shuffle Play")
                        enabled: root.selectedPlaylistTracks.length > 0
                        onClicked: player.playPlaylist(root.selectedPlaylistId, -1, true)
                    }

                    Button {
                        text: qsTr("+ Add Songs")
                        enabled: root.songsModel.length > 0
                        onClicked: addSongsDialog.open()
                    }

                    Button {
                        text: qsTr("Rename")
                        onClicked: renameDialog.open()
                    }

                    Button {
                        text: qsTr("Export M3U8...")
                        onClicked: {
                            var pl = root.selectedPlaylistObj()
                            if (pl) {
                                root.requestExportM3u(pl.id, pl.name)
                            }
                        }
                    }

                    Button {
                        text: qsTr("Delete")
                        onClicked: deleteDialog.open()
                    }
                }

                Label {
                    visible: root.selectedPlaylistTracks.length === 0
                    Layout.fillWidth: true
                    Layout.topMargin: 16
                    text: qsTr("This playlist is empty. Use \"+ Add Songs\" above or right-click any track in Library or Search to add it.")
                    color: root.theme.textSecondary
                    font.pixelSize: 13
                    wrapMode: Text.Wrap
                }

                // Drag-and-drop reorderable playlist tracks
                ListView {
                    id: playlistTracksList
                    visible: root.selectedPlaylistTracks.length > 0
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    spacing: 4
                    model: root.selectedPlaylistTracks
                    boundsBehavior: Flickable.StopAtBounds
                    Component.onCompleted: ScrollPhysics.installOverscrollFilter(playlistTracksList)
                    ScrollBar.vertical: OverlayScrollBar {
                        policy: playlistTracksList.contentHeight + playlistTracksList.topMargin + playlistTracksList.bottomMargin > playlistTracksList.height + 0.5
                            ? ScrollBar.AsNeeded
                            : ScrollBar.AlwaysOff
                    }

                    delegate: Item {
                        id: rowContainer
                        required property int index
                        required property var modelData
                        width: ListView.view.width
                        height: 56

                        readonly property bool isCurrent: !modelData.missing && player.currentFilePath === modelData.absolutePath
                        readonly property bool isDragging: root.draggingTrackIndex === index
                        readonly property bool isContextTarget: trackContextMenu.opened && trackContextMenu.contextIndex === index

                        DropArea {
                            id: rowDropArea
                            anchors.fill: parent
                            keys: ["playlist-track"]
                            onDropped: function(drop) {
                                var fromIdx = root.draggingTrackIndex
                                var toIdx = rowContainer.index
                                root.draggingTrackIndex = -1
                                if (fromIdx >= 0 && fromIdx !== toIdx) {
                                    player.reorderPlaylistTrack(root.selectedPlaylistId, fromIdx, toIdx)
                                    root.refreshSelectedTracks()
                                }
                                drop.acceptProposedAction()
                            }
                        }

                        // Drop target top accent line
                        Rectangle {
                            visible: rowDropArea.containsDrag && root.draggingTrackIndex !== rowContainer.index
                            anchors.top: parent.top
                            anchors.left: parent.left
                            anchors.right: parent.right
                            height: 2
                            color: root.theme.borderAccent
                            z: 10
                        }

                        Rectangle {
                            id: trackRowRect
                            width: parent.width
                            height: parent.height
                            radius: 8
                            opacity: rowContainer.isDragging ? 0.55 : (modelData.missing ? 0.65 : 1.0)
                            color: rowContainer.isCurrent ? root.theme.bgRowSelected : ((rowMouse.containsMouse || rowContainer.isContextTarget) ? root.theme.bgRowHover : root.theme.bgSurfaceAlt)
                            border.color: rowDropArea.containsDrag ? root.theme.borderAccent : ((rowContainer.isCurrent || rowContainer.isContextTarget) ? root.theme.borderAccent : "transparent")
                            border.width: 1

                            Drag.active: dragHandleMouse.drag.active
                            Drag.keys: ["playlist-track"]
                            Drag.hotSpot.x: width / 2
                            Drag.hotSpot.y: height / 2

                            MouseArea {
                                id: rowMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                cursorShape: modelData.missing ? Qt.ArrowCursor : Qt.PointingHandCursor
                                onClicked: function(mouse) {
                                    if (mouse.button === Qt.RightButton) {
                                        root.openTrackContextMenu(rowContainer.index, modelData, rowMouse, mouse.x, mouse.y)
                                    } else if (!modelData.missing) {
                                        player.playPlaylist(root.selectedPlaylistId, rowContainer.index, false)
                                    }
                                }
                                onPressAndHold: function(mouse) {
                                    root.openTrackContextMenu(rowContainer.index, modelData, rowMouse, mouse.x, mouse.y)
                                }
                            }

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 8
                                anchors.rightMargin: 8
                                spacing: 8

                                // Drag handle
                                Rectangle {
                                    Layout.preferredWidth: 24
                                    Layout.preferredHeight: 36
                                    radius: 4
                                    color: dragHandleMouse.containsMouse ? root.theme.bgElevated : "transparent"

                                    Label {
                                        anchors.centerIn: parent
                                        text: "⋮⋮"
                                        color: root.theme.textMuted
                                        font.pixelSize: 14
                                        Accessible.ignored: true
                                    }

                                    MouseArea {
                                        id: dragHandleMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.OpenHandCursor
                                        drag.target: dragProxy
                                        drag.axis: Drag.YAxis

                                        onPressed: function(mouse) {
                                            root.draggingTrackIndex = rowContainer.index
                                            var pt = mapToItem(playlistTracksList, mouse.x, mouse.y)
                                            dragProxy.x = 0
                                            dragProxy.y = pt.y - 24
                                            dragProxy.labelText = modelData.title
                                            dragProxy.visible = true
                                        }

                                        onPositionChanged: function(mouse) {
                                            if (pressed) {
                                                var pt = mapToItem(playlistTracksList, mouse.x, mouse.y)
                                                dragProxy.y = pt.y - 24
                                            }
                                        }

                                        onReleased: {
                                            dragProxy.Drag.drop()
                                            dragProxy.visible = false
                                            root.draggingTrackIndex = -1
                                        }
                                    }
                                }

                                Label {
                                    text: (rowContainer.index + 1) + "."
                                    color: root.theme.textMuted
                                    font.pixelSize: 12
                                    font.family: "monospace"
                                    Layout.preferredWidth: 26
                                    horizontalAlignment: Text.AlignRight
                                }

                                // Artwork
                                Rectangle {
                                    Layout.preferredWidth: 36
                                    Layout.preferredHeight: 36
                                    radius: 5
                                    color: root.theme.bgArtwork
                                    clip: true

                                    Image {
                                        anchors.fill: parent
                                        source: modelData.artworkUrl || ""
                                        fillMode: Image.PreserveAspectCrop
                                        asynchronous: true
                                        cache: true
                                        visible: status === Image.Ready
                                    }

                                    Label {
                                        anchors.centerIn: parent
                                        visible: !modelData.artworkUrl || modelData.artworkUrl.length === 0
                                        text: modelData.missing ? "!" : "♪"
                                        color: modelData.missing ? root.theme.warningText : root.theme.textMuted
                                        font.pixelSize: 16
                                        Accessible.ignored: true
                                    }
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 1

                                    Label {
                                        Layout.fillWidth: true
                                        text: modelData.title
                                        color: modelData.missing ? root.theme.warningText : (rowContainer.isCurrent ? root.theme.textAccent : root.theme.textPrimary)
                                        font.pixelSize: 13
                                        font.weight: Font.Medium
                                        elide: Text.ElideRight
                                    }

                                    Label {
                                        Layout.fillWidth: true
                                        text: modelData.missing
                                              ? qsTr("Missing: %1 (auto-relinks when moved into a watched folder)").arg(modelData.relativePath)
                                              : qsTr("%1 • %2").arg(modelData.artist).arg(modelData.album)
                                        color: root.theme.textSecondary
                                        font.pixelSize: 11
                                        elide: Text.ElideRight
                                    }
                                }

                                Label {
                                    visible: !root.isCompact
                                    text: root.formatTimeFn(modelData.durationSecs)
                                    color: root.theme.textSecondary
                                    font.pixelSize: 12
                                    font.family: "monospace"
                                }

                                ToolButton {
                                    id: plTrackCompactMenuBtn
                                    visible: root.isCompact
                                    text: "⋯"
                                    implicitWidth: 36
                                    implicitHeight: 36
                                    font.pixelSize: 16
                                    Accessible.role: Accessible.Button
                                    Accessible.name: qsTr("More options for %1").arg(modelData.title)
                                    onClicked: root.openTrackContextMenu(rowContainer.index, modelData, plTrackCompactMenuBtn, 0, plTrackCompactMenuBtn.height)
                                }
                            }
                        }
                    }

                    // Floating visual proxy for drag-and-drop reordering
                    Rectangle {
                        id: dragProxy
                        property string labelText: ""
                        visible: false
                        width: playlistTracksList.width
                        height: 44
                        radius: 8
                        color: root.theme.accent
                        border.color: root.theme.accentBright
                        border.width: 1
                        opacity: 0.9
                        z: 100

                        Drag.active: visible
                        Drag.keys: ["playlist-track"]
                        Drag.hotSpot.x: width / 2
                        Drag.hotSpot.y: height / 2

                        Label {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left
                            anchors.leftMargin: 16
                            anchors.right: parent.right
                            anchors.rightMargin: 16
                            text: "⋮⋮  " + dragProxy.labelText
                            color: root.theme.textOnAccent
                            font.pixelSize: 13
                            font.weight: Font.DemiBold
                            elide: Text.ElideRight
                        }
                    }
                }
            }
        }
    }
}
