import QtQuick
import QtQuick.Controls
import QtQuick.Effects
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
    readonly property var activePlaylist: selectedPlaylistObj()
    // Compact only: the list is one screen and a playlist opens as a second one.
    property bool detailOpen: false
    // List and playlist sit side by side only when both fit; otherwise (compact window,
    // or a desktop window squeezed by the queue panel) they stack as two screens.
    readonly property bool stacked: isCompact || width < 600

    // Window items the sheets blur behind themselves
    property Item sheetBackdropItem: null
    property Item sheetContentItem: null

    signal requestRefreshPlaylists()
    signal requestImportM3u()
    signal requestExportM3u(string playlistId, string playlistName)

    // Visual content of a playlist track row, shared by the list rows and the lifted
    // copy that follows the pointer while a row is being dragged.
    component PlaylistTrackRow: Rectangle {
        id: trackRow

        property var theme
        property var formatTimeFn
        property bool compact: false
        property var track: ({})
        property int number: 0
        property bool isCurrent: false
        property bool highlighted: false
        property bool outlined: false
        property bool lifted: false

        signal menuRequested(Item anchor)

        radius: 8
        opacity: track.missing ? 0.65 : 1.0
        color: lifted ? theme.bgElevated
             : isCurrent ? theme.navSelected
             : highlighted ? theme.bgHover
             : "transparent"
        border.color: outlined ? theme.borderAccent : "transparent"
        border.width: 1

        Behavior on color { ColorAnimation { duration: 140 } }

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 8
            anchors.rightMargin: 8
            spacing: 8

            Label {
                text: trackRow.number + "."
                color: trackRow.theme.textMuted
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
                color: trackRow.theme.bgArtwork
                clip: true

                Image {
                    anchors.fill: parent
                    source: trackRow.track.artworkUrl || ""
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    cache: true
                    visible: status === Image.Ready
                }

                Label {
                    anchors.centerIn: parent
                    visible: !trackRow.track.artworkUrl || trackRow.track.artworkUrl.length === 0
                    text: trackRow.track.missing ? "!" : "♪"
                    color: trackRow.track.missing ? trackRow.theme.warningText : trackRow.theme.textMuted
                    font.pixelSize: 16
                    Accessible.ignored: true
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 1

                Label {
                    Layout.fillWidth: true
                    text: trackRow.track.title || ""
                    color: trackRow.track.missing ? trackRow.theme.warningText : (trackRow.isCurrent ? trackRow.theme.textAccent : trackRow.theme.textPrimary)
                    font.pixelSize: 13
                    font.weight: Font.Medium
                    elide: Text.ElideRight
                }

                Label {
                    Layout.fillWidth: true
                    text: trackRow.track.missing
                          ? qsTr("Missing: %1 (auto-relinks when moved into a watched folder)").arg(trackRow.track.relativePath)
                          : qsTr("%1 • %2").arg(trackRow.track.artist).arg(trackRow.track.album)
                    color: trackRow.theme.textSecondary
                    font.pixelSize: 11
                    elide: Text.ElideRight
                }
            }

            Label {
                visible: !trackRow.compact
                text: trackRow.formatTimeFn ? trackRow.formatTimeFn(trackRow.track.durationSecs) : ""
                color: trackRow.theme.textSecondary
                font.pixelSize: 12
                font.family: "monospace"
            }

            IconButton {
                id: menuButton
                visible: trackRow.compact
                theme: trackRow.theme
                size: 34
                iconSize: 17
                icon: "more"
                tooltip: qsTr("More options for %1").arg(trackRow.track.title)
                onClicked: trackRow.menuRequested(menuButton)
            }
        }
    }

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

    // Select a playlist and (on compact) push its screen.
    function openPlaylist(playlistId) {
        selectPlaylist(playlistId)
        detailOpen = true
    }

    function showList() {
        detailOpen = false
    }

    onPlaylistsModelChanged: refreshSelectedTracks()
    // Narrowing into the stacked layout (e.g. opening the queue) keeps the playlist
    // that was on screen instead of jumping back to the list.
    onStackedChanged: if (stacked) detailOpen = activePlaylist !== null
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

    ActionMenu {
        id: playlistContextMenu
        theme: root.theme
        property var contextPlaylist: null
        headerTitle: contextPlaylist ? (contextPlaylist.name || "") : ""
        headerSubtitle: contextPlaylist ? qsTr("%1 songs").arg(contextPlaylist.trackCount || 0) : ""
        items: [
            {
                text: qsTr("Play"),
                enabled: playlistContextMenu.contextPlaylist !== null && playlistContextMenu.contextPlaylist.trackCount > 0,
                triggered: function() {
                    if (playlistContextMenu.contextPlaylist)
                        player.playPlaylist(playlistContextMenu.contextPlaylist.id, 0, false)
                }
            },
            {
                text: qsTr("Shuffle Play"),
                enabled: playlistContextMenu.contextPlaylist !== null && playlistContextMenu.contextPlaylist.trackCount > 0,
                triggered: function() {
                    if (playlistContextMenu.contextPlaylist)
                        player.playPlaylist(playlistContextMenu.contextPlaylist.id, -1, true)
                }
            },
            { separator: true },
            {
                text: qsTr("Rename..."),
                enabled: playlistContextMenu.contextPlaylist !== null,
                triggered: function() {
                    if (playlistContextMenu.contextPlaylist) {
                        root.selectPlaylist(playlistContextMenu.contextPlaylist.id)
                        root.openRenameSheet()
                    }
                }
            },
            {
                text: qsTr("Export M3U8..."),
                enabled: playlistContextMenu.contextPlaylist !== null,
                triggered: function() {
                    if (playlistContextMenu.contextPlaylist) {
                        root.requestExportM3u(playlistContextMenu.contextPlaylist.id, playlistContextMenu.contextPlaylist.name)
                    }
                }
            },
            { separator: true },
            {
                text: qsTr("Delete..."),
                enabled: playlistContextMenu.contextPlaylist !== null,
                destructive: true,
                triggered: function() {
                    if (playlistContextMenu.contextPlaylist) {
                        root.selectPlaylist(playlistContextMenu.contextPlaylist.id)
                        deleteDialog.open()
                    }
                }
            }
        ]
    }

    ActionMenu {
        id: trackContextMenu
        theme: root.theme
        property int contextIndex: -1
        property var contextTrack: null
        headerTitle: contextTrack ? (contextTrack.title || "") : ""
        headerSubtitle: contextTrack ? (contextTrack.artist || "") : ""
        headerArtworkUrl: contextTrack ? (contextTrack.artworkUrl || "") : ""
        items: [
            {
                text: qsTr("Play"),
                enabled: trackContextMenu.contextTrack !== null && !trackContextMenu.contextTrack.missing,
                triggered: function() {
                    if (trackContextMenu.contextIndex >= 0)
                        player.playPlaylist(root.selectedPlaylistId, trackContextMenu.contextIndex, false)
                }
            },
            { separator: true },
            {
                text: qsTr("Play Next"),
                enabled: trackContextMenu.contextTrack !== null && !trackContextMenu.contextTrack.missing,
                triggered: function() {
                    if (trackContextMenu.contextTrack)
                        player.playNext(trackContextMenu.contextTrack.id)
                }
            },
            {
                text: qsTr("Add to Up Next Queue"),
                enabled: trackContextMenu.contextTrack !== null && !trackContextMenu.contextTrack.missing,
                triggered: function() {
                    if (trackContextMenu.contextTrack)
                        player.addToQueue(trackContextMenu.contextTrack.id)
                }
            },
            { separator: true },
            {
                text: qsTr("Move Up"),
                enabled: trackContextMenu.contextIndex > 0,
                triggered: function() {
                    var idx = trackContextMenu.contextIndex
                    if (idx > 0) {
                        player.reorderPlaylistTrack(root.selectedPlaylistId, idx, idx - 1)
                        root.refreshSelectedTracks()
                    }
                }
            },
            {
                text: qsTr("Move Down"),
                enabled: trackContextMenu.contextIndex >= 0 && trackContextMenu.contextIndex < root.selectedPlaylistTracks.length - 1,
                triggered: function() {
                    var idx = trackContextMenu.contextIndex
                    if (idx >= 0 && idx < root.selectedPlaylistTracks.length - 1) {
                        player.reorderPlaylistTrack(root.selectedPlaylistId, idx, idx + 1)
                        root.refreshSelectedTracks()
                    }
                }
            },
            { separator: true },
            {
                text: trackContextMenu.revealInFileManagerText,
                enabled: trackContextMenu.contextTrack !== null && !!trackContextMenu.contextTrack.absolutePath && !trackContextMenu.contextTrack.missing,
                triggered: function() {
                    if (trackContextMenu.contextTrack && trackContextMenu.contextTrack.absolutePath)
                        player.revealInFileManager(trackContextMenu.contextTrack.absolutePath)
                }
            },
            { separator: true },
            {
                text: qsTr("Remove from Playlist"),
                enabled: trackContextMenu.contextIndex >= 0,
                destructive: true,
                triggered: function() {
                    if (trackContextMenu.contextIndex >= 0) {
                        player.removeTrackFromPlaylist(root.selectedPlaylistId, trackContextMenu.contextIndex)
                        root.refreshSelectedTracks()
                        root.requestRefreshPlaylists()
                    }
                }
            }
        ]
    }

    // Create / rename playlist sheet
    PlaylistNameSheet {
        id: nameSheet
        theme: root.theme
        backdropItem: root.sheetBackdropItem
        contentSourceItem: root.sheetContentItem
        playlists: root.playlistsModel

        onSubmitted: function(name) {
            if (nameSheet.renaming) {
                if (root.selectedPlaylistId.length > 0) {
                    player.renamePlaylist(root.selectedPlaylistId, name)
                    root.requestRefreshPlaylists()
                }
                return
            }
            var newId = player.createPlaylist(name)
            // Refresh first so the new id resolves when it's selected.
            root.requestRefreshPlaylists()
            if (newId && newId.length > 0)
                root.openPlaylist(newId)
        }
    }

    function openRenameSheet() {
        var pl = selectedPlaylistObj()
        if (pl)
            nameSheet.openRename(pl.name)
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
                root.detailOpen = false
                root.requestRefreshPlaylists()
            }
        }

        Label {
            width: Math.max(200, deleteDialog.width - 48)
            text: {
                var pl = root.selectedPlaylistObj()
                return qsTr("Delete \"%1\"? Your audio files on disk will not be touched.")
                    .arg(pl ? pl.name : "")
            }
            color: root.theme.textPrimary
            wrapMode: Text.Wrap
        }
    }

    // Add Songs sheet
    AddSongsSheet {
        id: addSongsSheet
        theme: root.theme
        backdropItem: root.sheetBackdropItem
        contentSourceItem: root.sheetContentItem
        songs: root.songsModel
        playlistName: root.activePlaylist ? root.activePlaylist.name : ""
        playlistTracks: root.selectedPlaylistTracks

        onAddRequested: function(trackId) {
            if (player.addTrackToPlaylist(root.selectedPlaylistId, trackId)) {
                root.refreshSelectedTracks()
                root.requestRefreshPlaylists()
            }
        }
    }

    ActionMenu {
        id: playlistActionsMenu
        theme: root.theme
        headerTitle: root.activePlaylist ? (root.activePlaylist.name || "") : ""
        items: [
            {
                text: qsTr("Rename..."),
                triggered: function() { root.openRenameSheet() }
            },
            {
                text: qsTr("Export M3U8..."),
                triggered: function() {
                    var pl = root.selectedPlaylistObj()
                    if (pl)
                        root.requestExportM3u(pl.id, pl.name)
                }
            },
            { separator: true },
            {
                text: qsTr("Delete..."),
                destructive: true,
                triggered: function() { deleteDialog.open() }
            }
        ]
    }

    // Desktop: list and playlist side by side. Compact: two screens, the
    // playlist sliding in over the list.
    Item {
        id: panes
        anchors.fill: parent
        clip: root.stacked

        readonly property int listWidth: 260
        readonly property int gap: 16

        // Playlist list
        Rectangle {
            id: listPane
            width: root.stacked ? panes.width : panes.listWidth
            height: panes.height
            x: root.stacked && root.detailOpen ? -panes.width * 0.25 : 0
            opacity: root.stacked && root.detailOpen ? 0 : 1
            visible: opacity > 0
            Behavior on x {
                enabled: root.stacked
                NumberAnimation { duration: 300; easing.type: Easing.OutQuart }
            }
            Behavior on opacity {
                enabled: root.stacked
                NumberAnimation { duration: 220; easing.type: Easing.OutCubic }
            }

            radius: 10
            color: root.stacked ? "transparent" : root.theme.bgPanel
            border.color: root.stacked ? "transparent" : root.theme.borderGlass
            border.width: root.stacked ? 0 : 1

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: root.stacked ? 0 : 12
                spacing: 10

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 6

                    Label {
                        text: qsTr("Playlists")
                        color: root.theme.textPrimary
                        font.pixelSize: 14
                        font.weight: Font.DemiBold
                    }

                    Label {
                        visible: root.playlistsModel.length > 0
                        text: root.playlistsModel.length
                        color: root.theme.textMuted
                        font.pixelSize: 12
                        font.weight: Font.Medium
                        font.features: { "tnum": 1 }
                    }

                    Item { Layout.fillWidth: true }

                    IconButton {
                        theme: root.theme
                        tonal: true
                        size: 32
                        iconSize: 15
                        icon: "import"
                        tooltip: qsTr("Import .m3u / .m3u8 playlist")
                        onClicked: root.requestImportM3u()
                    }

                    IconButton {
                        theme: root.theme
                        tonal: true
                        size: 32
                        iconSize: 15
                        icon: "plus"
                        text: qsTr("New")
                        tooltip: qsTr("Create new playlist")
                        onClicked: nameSheet.openCreate()
                    }
                }

                Label {
                    visible: root.playlistsModel.length === 0
                    Layout.fillWidth: true
                    Layout.topMargin: 8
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
                    // Breathing room under the last item, which scrolls up to the transport bar
                    bottomMargin: 16
                    spacing: root.stacked ? 6 : 4
                    cacheBuffer: 960
                    model: root.playlistsModel
                    boundsBehavior: Flickable.StopAtBounds
                    rebound: Transition { NumberAnimation { properties: "x,y"; duration: 420; easing.type: Easing.OutQuint } }
                    Component.onCompleted: ScrollPhysics.installOverscrollFilter(playlistsList)
                    ScrollBar.vertical: OverlayScrollBar {
                        policy: playlistsList.contentHeight + playlistsList.topMargin + playlistsList.bottomMargin > playlistsList.height + 0.5
                            ? ScrollBar.AsNeeded
                            : ScrollBar.AlwaysOff
                    }

                    delegate: Rectangle {
                        id: plRow
                        required property var modelData
                        width: ListView.view.width
                        height: root.stacked ? 64 : 52
                        radius: root.stacked ? 10 : 8
                        // Selection only means something when the playlist is shown beside the list.
                        readonly property bool isSelected: !root.stacked && modelData.id === root.selectedPlaylistId
                        readonly property bool isContextTarget: playlistContextMenu.opened && playlistContextMenu.contextPlaylist && playlistContextMenu.contextPlaylist.id === modelData.id
                        color: isSelected ? root.theme.navSelected
                             : plMouse.pressed ? root.theme.bgPressed
                             : (plMouse.containsMouse || isContextTarget) ? root.theme.bgHover
                             : "transparent"
                        border.color: (isSelected || isContextTarget) ? root.theme.borderAccent : "transparent"
                        border.width: 1
                        Behavior on color { ColorAnimation { duration: 120 } }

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
                                    root.openPlaylistContextMenu(plRow.modelData, plMouse, mouse.x, mouse.y)
                                } else {
                                    root.openPlaylist(plRow.modelData.id)
                                }
                            }
                        }

                        TapHandler {
                            acceptedDevices: PointerDevice.TouchScreen
                            gesturePolicy: TapHandler.DragThreshold
                            grabPermissions: PointerHandler.ApprovesTakeOverByAnything
                            longPressThreshold: 0.5
                            onLongPressed: {
                                root.openPlaylistContextMenu(plRow.modelData, plMouse, point.position.x, point.position.y)
                            }
                        }

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: root.stacked ? 10 : 8
                            anchors.rightMargin: 10
                            spacing: 12

                            Rectangle {
                                readonly property int tileSize: root.stacked ? 44 : 36
                                Layout.preferredWidth: tileSize
                                Layout.preferredHeight: tileSize
                                radius: 8
                                gradient: Gradient {
                                    orientation: Gradient.Vertical
                                    GradientStop { position: 0.0; color: root.theme.withAlpha(root.theme.accent, root.theme.isLight ? 0.18 : 0.28) }
                                    GradientStop { position: 1.0; color: root.theme.withAlpha(root.theme.accentAlt, root.theme.isLight ? 0.12 : 0.20) }
                                }

                                Glyph {
                                    anchors.centerIn: parent
                                    width: root.stacked ? 20 : 17
                                    height: width
                                    name: "playlists"
                                    color: root.theme.textAccent
                                }
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 2

                                Label {
                                    Layout.fillWidth: true
                                    text: plRow.modelData.name
                                    color: plRow.isSelected ? root.theme.textAccent : root.theme.textPrimary
                                    font.pixelSize: root.stacked ? 14 : 13
                                    font.weight: Font.DemiBold
                                    elide: Text.ElideRight
                                }

                                Label {
                                    Layout.fillWidth: true
                                    text: plRow.modelData.missingCount > 0
                                          ? qsTr("%1 tracks • %2 • %3 missing")
                                                .arg(plRow.modelData.trackCount)
                                                .arg(root.formatTimeFn(plRow.modelData.totalDurationSecs))
                                                .arg(plRow.modelData.missingCount)
                                          : qsTr("%1 tracks • %2")
                                                .arg(plRow.modelData.trackCount)
                                                .arg(root.formatTimeFn(plRow.modelData.totalDurationSecs))
                                    color: plRow.modelData.missingCount > 0 ? root.theme.warningText : root.theme.textSecondary
                                    font.pixelSize: 11
                                    elide: Text.ElideRight
                                }
                            }

                            Glyph {
                                visible: root.stacked
                                Layout.preferredWidth: 16
                                Layout.preferredHeight: 16
                                name: "chevron-right"
                                color: root.theme.textMuted
                            }
                        }
                    }
                }
            }
        }

        // Selected playlist: tracks, actions and drag-to-reorder list
        Rectangle {
            id: detailPane
            width: root.stacked ? panes.width : Math.max(0, panes.width - panes.listWidth - panes.gap)
            height: panes.height
            x: root.stacked ? (root.detailOpen ? 0 : panes.width) : panes.listWidth + panes.gap
            visible: !root.stacked || root.detailOpen || detailSlide.running
            Behavior on x {
                enabled: root.stacked
                NumberAnimation { id: detailSlide; duration: 300; easing.type: Easing.OutQuart }
            }

            radius: 10
            clip: true
            color: root.stacked ? "transparent" : root.theme.bgPanel
            border.color: root.stacked ? "transparent" : root.theme.borderGlass
            border.width: root.stacked ? 0 : 1

            // Empty state when no playlist selected
            ColumnLayout {
                visible: !root.activePlaylist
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
                        onClicked: nameSheet.openCreate()
                    }

                    Button {
                        text: qsTr("Import M3U8...")
                        onClicked: root.requestImportM3u()
                    }
                }
            }

            // Active playlist content
            ColumnLayout {
                visible: root.activePlaylist !== null
                anchors.fill: parent
                anchors.margins: root.stacked ? 0 : 14
                spacing: 12

                BackButton {
                    visible: root.stacked
                    theme: root.theme
                    text: qsTr("Playlists")
                    onClicked: root.showList()
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2

                    Label {
                        Layout.fillWidth: true
                        text: root.activePlaylist ? root.activePlaylist.name : ""
                        color: root.theme.textPrimary
                        font.pixelSize: root.stacked ? 22 : 20
                        font.weight: Font.Bold
                        font.letterSpacing: -0.3
                        elide: Text.ElideRight
                        Accessible.role: Accessible.Heading
                    }

                    Label {
                        Layout.fillWidth: true
                        text: {
                            var pl = root.activePlaylist
                            if (!pl) return ""
                            var base = qsTr("%1 tracks • %2").arg(pl.trackCount).arg(root.formatTimeFn(pl.totalDurationSecs))
                            return root.stacked ? base : qsTr("%1 • Drag rows to reorder").arg(base)
                        }
                        color: root.theme.textSecondary
                        font.pixelSize: 12
                        elide: Text.ElideRight
                    }
                }

                // Primary actions up front; the rest live in the ⋯ menu.
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    IconButton {
                        theme: root.theme
                        primary: true
                        size: 38
                        iconSize: 15
                        icon: "play"
                        text: qsTr("Play")
                        tooltip: qsTr("Play playlist")
                        enabled: root.selectedPlaylistTracks.length > 0
                        onClicked: player.playPlaylist(root.selectedPlaylistId, 0, false)
                    }

                    IconButton {
                        theme: root.theme
                        tonal: true
                        size: 38
                        iconSize: 15
                        icon: "shuffle"
                        text: qsTr("Shuffle")
                        tooltip: qsTr("Shuffle play playlist")
                        enabled: root.selectedPlaylistTracks.length > 0
                        onClicked: player.playPlaylist(root.selectedPlaylistId, -1, true)
                    }

                    IconButton {
                        theme: root.theme
                        tonal: true
                        size: 38
                        iconSize: 16
                        icon: "plus"
                        text: root.stacked || detailPane.width < 440 ? "" : qsTr("Add Songs")
                        tooltip: qsTr("Add songs to playlist")
                        enabled: root.songsModel.length > 0
                        onClicked: addSongsSheet.open()
                    }

                    Item { Layout.fillWidth: true }

                    IconButton {
                        id: playlistMoreButton
                        theme: root.theme
                        tonal: true
                        size: 38
                        iconSize: 17
                        icon: "more"
                        tooltip: qsTr("More playlist actions")
                        onClicked: playlistActionsMenu.popup(playlistMoreButton, 0, playlistMoreButton.height + 4)
                    }
                }

                Label {
                    visible: root.selectedPlaylistTracks.length === 0
                    Layout.fillWidth: true
                    Layout.topMargin: 16
                    text: qsTr("This playlist is empty. Tap + to add songs, or right-click any track in Library or Search to add it.")
                    color: root.theme.textSecondary
                    font.pixelSize: 13
                    wrapMode: Text.Wrap
                }

                Item {
                    visible: root.selectedPlaylistTracks.length === 0
                    Layout.fillHeight: true
                }

                // Rows reorder by dragging them: the row lifts off the list, follows the
                // pointer, and the rows around it slide aside to make room.
                ListView {
                    id: playlistTracksList
                    visible: root.selectedPlaylistTracks.length > 0
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    // Breathing room under the last item, which scrolls up to the transport bar
                    bottomMargin: 16
                    spacing: 4
                    cacheBuffer: 960
                    model: root.selectedPlaylistTracks
                    boundsBehavior: Flickable.StopAtBounds
                    rebound: Transition { NumberAnimation { properties: "x,y"; duration: 420; easing.type: Easing.OutQuint } }
                    Component.onCompleted: ScrollPhysics.installOverscrollFilter(playlistTracksList)
                    ScrollBar.vertical: OverlayScrollBar {
                        policy: playlistTracksList.contentHeight + playlistTracksList.topMargin + playlistTracksList.bottomMargin > playlistTracksList.height + 0.5
                            ? ScrollBar.AsNeeded
                            : ScrollBar.AlwaysOff
                    }

                    ListReorder {
                        id: trackReorder
                        view: playlistTracksList
                        ghost: trackDragGhost
                        rowHeight: 56
                        onMoveRequested: function(from, to) {
                            if (player.reorderPlaylistTrack(root.selectedPlaylistId, from, to))
                                root.refreshSelectedTracks()
                        }
                    }

                    delegate: Item {
                        id: rowContainer
                        required property int index
                        required property var modelData
                        width: ListView.view.width
                        height: trackReorder.rowHeight

                        readonly property bool isCurrent: !modelData.missing && player.currentFilePath === modelData.absolutePath
                        readonly property bool isDragging: trackReorder.from === index
                        readonly property bool isContextTarget: trackContextMenu.opened && trackContextMenu.contextIndex === index
                        readonly property int slotShift: trackReorder.shiftFor(index)

                        MouseArea {
                            id: rowMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            acceptedButtons: Qt.LeftButton | Qt.RightButton
                            cursorShape: rowContainer.isDragging ? Qt.ClosedHandCursor : (rowContainer.modelData.missing ? Qt.ArrowCursor : Qt.PointingHandCursor)

                            property real pressY: 0
                            property bool canDrag: false
                            property bool dragged: false

                            onPressed: function(mouse) {
                                pressY = mouse.y
                                dragged = false
                                // Mouse drags reorder the row; touch drags keep scrolling the list (0 == Qt::MouseEventNotSynthesized).
                                canDrag = mouse.button === Qt.LeftButton && !trackReorder.active
                                    && (mouse.source === undefined || mouse.source === 0)
                                preventStealing = canDrag
                            }
                            onPositionChanged: function(mouse) {
                                if (!pressed || !canDrag)
                                    return
                                var pointerY = mapToItem(playlistTracksList, mouse.x, mouse.y).y
                                if (dragged) {
                                    trackReorder.move(pointerY)
                                } else if (Math.abs(mouse.y - pressY) >= Qt.styleHints.startDragDistance) {
                                    dragged = true
                                    trackReorder.begin(rowContainer.index, rowContainer.modelData, rowContainer, pressY, pointerY)
                                }
                            }
                            onReleased: if (dragged) trackReorder.end(true)
                            onCanceled: if (dragged) trackReorder.end(false)
                            onClicked: function(mouse) {
                                if (dragged)
                                    return
                                if (mouse.button === Qt.RightButton) {
                                    root.openTrackContextMenu(rowContainer.index, rowContainer.modelData, rowMouse, mouse.x, mouse.y)
                                } else if (!rowContainer.modelData.missing) {
                                    player.playPlaylist(root.selectedPlaylistId, rowContainer.index, false)
                                }
                            }
                        }

                        TapHandler {
                            acceptedDevices: PointerDevice.TouchScreen
                            gesturePolicy: TapHandler.DragThreshold
                            grabPermissions: PointerHandler.ApprovesTakeOverByAnything
                            longPressThreshold: 0.5
                            onLongPressed: {
                                if (!rowMouse.dragged) {
                                    root.openTrackContextMenu(rowContainer.index, rowContainer.modelData, rowMouse, point.position.x, point.position.y)
                                }
                            }
                        }

                        PlaylistTrackRow {
                            width: parent.width
                            height: parent.height
                            y: rowContainer.slotShift * trackReorder.rowStride
                            Behavior on y { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                            visible: !rowContainer.isDragging
                            theme: root.theme
                            formatTimeFn: root.formatTimeFn
                            compact: root.stacked
                            track: rowContainer.modelData
                            number: rowContainer.index + 1 + rowContainer.slotShift
                            isCurrent: rowContainer.isCurrent
                            highlighted: (rowMouse.containsMouse && !trackReorder.active) || rowContainer.isContextTarget
                            outlined: rowContainer.isCurrent || rowContainer.isContextTarget
                            onMenuRequested: function(anchor) {
                                root.openTrackContextMenu(rowContainer.index, rowContainer.modelData, anchor, 0, anchor.height)
                            }
                        }
                    }

                    // The dragged row, lifted above the list while it follows the pointer.
                    PlaylistTrackRow {
                        id: trackDragGhost
                        readonly property var dragTrack: trackReorder.item || ({})
                        visible: trackReorder.active
                        width: playlistTracksList.width
                        height: trackReorder.rowHeight
                        z: 100
                        theme: root.theme
                        formatTimeFn: root.formatTimeFn
                        compact: root.stacked
                        track: dragTrack
                        number: trackReorder.to + 1
                        isCurrent: !!dragTrack.absolutePath && !dragTrack.missing && player.currentFilePath === dragTrack.absolutePath
                        lifted: trackReorder.lifted
                        outlined: true

                        layer.enabled: visible
                        layer.effect: MultiEffect {
                            shadowEnabled: true
                            shadowColor: root.theme.modalShadow
                            shadowBlur: 0.9
                            blurMax: 32
                            shadowOpacity: trackDragGhost.lifted ? 0.9 : 0.0
                            shadowVerticalOffset: trackDragGhost.lifted ? 8 : 0
                            autoPaddingEnabled: true
                            Behavior on shadowOpacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                            Behavior on shadowVerticalOffset { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                        }
                    }
                }
            }
        }
    }
}
