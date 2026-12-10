import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import Music.Player

ApplicationWindow {
    id: window
    width: 1120
    height: 740
    minimumWidth: 360
    minimumHeight: 560
    visible: true
    title: player.hasTrack ? qsTr("%1 — MusicPlayer").arg(player.currentTitle) : qsTr("MusicPlayer")
    color: "#111216"

    readonly property bool isCompact: width < 700
    property int activeTab: 0
    property int librarySubTab: 0 // 0 = Songs, 1 = Albums, 2 = Artists
    property string selectedArtistFilter: ""
    property string selectedAlbumFilter: ""
    property bool showFoldersPanel: false
    property bool showQueuePanel: false
    property real lastNonZeroVolume: 1.0

    property var songsModel: []
    property var albumsModel: []
    property var artistsModel: []
    property var foldersModel: []
    property var playlistsModel: []
    property var queueState: ({ current: null, upNext: [], upcoming: [] })

    property string pendingExportPlaylistId: ""
    property string pendingAddTrackId: ""
    property string pendingAddTrackTitle: ""

    readonly property var speedOptions: [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
    readonly property var navItems: [
        { label: qsTr("Library") },
        { label: qsTr("Playlists") },
        { label: qsTr("Search") },
        { label: qsTr("Equalizer") }
    ]

    function formatTime(totalSeconds) {
        if (!isFinite(totalSeconds) || totalSeconds < 0)
            return "0:00"
        var whole = Math.floor(totalSeconds)
        var hours = Math.floor(whole / 3600)
        var minutes = Math.floor((whole % 3600) / 60)
        var seconds = whole % 60
        var secStr = seconds < 10 ? "0" + seconds : "" + seconds
        if (hours > 0) {
            var minStr = minutes < 10 ? "0" + minutes : "" + minutes
            return hours + ":" + minStr + ":" + secStr
        }
        return minutes + ":" + secStr
    }

    function formatAudioSpec(formatName, sampleRate, channels) {
        var parts = []
        if (formatName && formatName.length > 0)
            parts.push(formatName)
        if (sampleRate > 0)
            parts.push((sampleRate / 1000.0).toFixed(1) + " kHz")
        if (channels === 1)
            parts.push(qsTr("Mono"))
        else if (channels === 2)
            parts.push(qsTr("Stereo"))
        else if (channels > 2)
            parts.push(qsTr("%1 ch").arg(channels))
        return parts.join(" • ")
    }

    function cycleSpeed() {
        var cur = player.playbackSpeed
        for (var i = 0; i < speedOptions.length; i++) {
            if (speedOptions[i] > cur + 0.01) {
                player.applyPlaybackSpeed(speedOptions[i])
                return
            }
        }
        player.applyPlaybackSpeed(speedOptions[0])
    }

    function refreshLibraryModels() {
        try {
            songsModel = JSON.parse(player.librarySongsJson(selectedArtistFilter, selectedAlbumFilter))
            albumsModel = JSON.parse(player.libraryAlbumsJson(selectedArtistFilter))
            artistsModel = JSON.parse(player.libraryArtistsJson())
            foldersModel = JSON.parse(player.watchedFoldersJson())
        } catch (err) {
            songsModel = []
            albumsModel = []
            artistsModel = []
            foldersModel = []
        }
        refreshPlaylistsModel()
        refreshQueueState()
        if (searchView) {
            searchView.refreshSearch()
        }
    }

    function refreshPlaylistsModel() {
        try {
            playlistsModel = JSON.parse(player.playlistsJson())
        } catch (err) {
            playlistsModel = []
        }
        if (playlistsView) {
            playlistsView.refreshSelectedTracks()
        }
        if (searchView) {
            searchView.refreshSearch()
        }
    }

    function refreshQueueState() {
        try {
            queueState = JSON.parse(player.queueStateJson())
        } catch (err) {
            queueState = { current: null, upNext: [], upcoming: [] }
        }
    }

    function playFilteredSongsAt(idx) {
        var ids = []
        for (var i = 0; i < songsModel.length; i++) {
            ids.push(songsModel[i].id)
        }
        player.playTrackList(JSON.stringify(ids), idx)
    }

    function openAddTrackToPlaylistDialog(trackId, trackTitle) {
        pendingAddTrackId = trackId
        pendingAddTrackTitle = trackTitle
        addToPlaylistDialog.open()
    }

    function clearLibraryFilters() {
        selectedArtistFilter = ""
        selectedAlbumFilter = ""
        refreshLibraryModels()
    }

    PlayerController {
        id: player

        onLibraryRevisionChanged: window.refreshLibraryModels()
        onPlaylistsRevisionChanged: window.refreshPlaylistsModel()
        onQueueRevisionChanged: window.refreshQueueState()
    }

    Component.onCompleted: {
        volumeSlider.value = player.volume
        refreshLibraryModels()
        var arg = player.initialFileArg()
        if (arg && arg.length > 0) {
            player.openFile(arg)
        }
    }

    Timer {
        id: progressTimer
        interval: 100
        running: player.playing
        repeat: true
        onTriggered: player.syncState()
    }

    // Lightweight poll for off-thread background scans and live directory watcher updates.
    Timer {
        id: librarySyncTimer
        interval: 400
        running: !player.playing
        repeat: true
        onTriggered: player.syncState()
    }

    FileDialog {
        id: fileDialog
        title: qsTr("Open Audio File")
        nameFilters: [
            qsTr("Audio files (*.mp3 *.flac *.wav *.ogg *.oga *.aac *.m4a *.opus)"),
            qsTr("All files (*)")
        ]
        onAccepted: {
            player.openFile(selectedFile.toString())
        }
    }

    FolderDialog {
        id: folderDialog
        title: qsTr("Add Music Folder to Library")
        onAccepted: {
            player.addMusicFolder(selectedFolder.toString())
        }
    }

    FileDialog {
        id: importM3uDialog
        title: qsTr("Import M3U / M3U8 Playlist")
        fileMode: FileDialog.OpenFile
        nameFilters: [
            qsTr("M3U Playlists (*.m3u8 *.m3u)"),
            qsTr("All files (*)")
        ]
        onAccepted: {
            var newId = player.importPlaylistM3u(selectedFile.toString())
            window.refreshPlaylistsModel()
            if (newId && newId.length > 0) {
                window.activeTab = 1
                playlistsView.selectPlaylist(newId)
            }
        }
    }

    FileDialog {
        id: exportM3uDialog
        title: qsTr("Export Playlist as M3U8")
        fileMode: FileDialog.SaveFile
        defaultSuffix: "m3u8"
        nameFilters: [
            qsTr("UTF-8 M3U8 Playlist (*.m3u8)"),
            qsTr("M3U Playlist (*.m3u)")
        ]
        onAccepted: {
            if (window.pendingExportPlaylistId.length > 0) {
                player.exportPlaylistM3u(window.pendingExportPlaylistId, selectedFile.toString())
                window.pendingExportPlaylistId = ""
            }
        }
    }

    // Reusable picker dialog to add any Library or Search song to a virtual playlist
    Dialog {
        id: addToPlaylistDialog
        title: qsTr("Add to Virtual Playlist")
        modal: true
        anchors.centerIn: Overlay.overlay
        standardButtons: Dialog.Close
        width: Math.min(window.width - 32, 380)
        height: Math.min(window.height - 96, 380)

        onOpened: {
            quickNewPlaylistField.text = ""
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: 10

            Label {
                Layout.fillWidth: true
                text: qsTr("Track: %1").arg(window.pendingAddTrackTitle)
                color: "#93C5FD"
                font.pixelSize: 12
                elide: Text.ElideRight
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 6

                TextField {
                    id: quickNewPlaylistField
                    Layout.fillWidth: true
                    placeholderText: qsTr("Or create new playlist...")
                }

                Button {
                    text: qsTr("Create & Add")
                    enabled: quickNewPlaylistField.text.trim().length > 0
                    onClicked: {
                        var newId = player.createPlaylist(quickNewPlaylistField.text.trim())
                        if (newId && newId.length > 0) {
                            player.addTrackToPlaylist(newId, window.pendingAddTrackId)
                            window.refreshPlaylistsModel()
                            addToPlaylistDialog.close()
                        }
                    }
                }
            }

            ListView {
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                spacing: 4
                model: window.playlistsModel
                ScrollBar.vertical: ScrollBar {}

                delegate: ItemDelegate {
                    required property var modelData
                    width: ListView.view.width
                    text: qsTr("%1 (%2 tracks)").arg(modelData.name).arg(modelData.trackCount)
                    onClicked: {
                        player.addTrackToPlaylist(modelData.id, window.pendingAddTrackId)
                        window.refreshPlaylistsModel()
                        addToPlaylistDialog.close()
                    }
                }
            }
        }
    }

    Shortcut {
        sequence: "Space"
        enabled: !(window.activeFocusItem instanceof TextInput)
        onActivated: {
            if (player.hasTrack) {
                player.togglePlayback()
            }
        }
    }

    Shortcut {
        sequences: [StandardKey.Open]
        onActivated: fileDialog.open()
    }

    Shortcut {
        sequences: [StandardKey.Find]
        onActivated: {
            window.activeTab = 2
            searchView.focusInput()
        }
    }

    DropArea {
        anchors.fill: parent
        onDropped: function(drop) {
            if (drop.hasUrls && drop.urls.length > 0) {
                player.openFile(drop.urls[0].toString())
                drop.acceptProposedAction()
            }
        }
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
                Layout.preferredWidth: 224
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
                        Layout.bottomMargin: 6
                    }

                    Button {
                        Layout.fillWidth: true
                        text: qsTr("Add Music Folder...")
                        highlighted: true
                        onClicked: folderDialog.open()
                    }

                    Button {
                        Layout.fillWidth: true
                        text: qsTr("Open Audio File...")
                        onClicked: fileDialog.open()
                    }

                    Item { Layout.preferredHeight: 6 }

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
                        text: player.libraryScanning
                              ? qsTr("Scanning library...")
                              : qsTr("%1 songs • %2 albums").arg(player.libraryTrackCount).arg(player.libraryAlbumCount)
                        color: player.libraryScanning ? "#60A5FA" : "#9CA3AF"
                        font.pixelSize: 12
                    }

                    Label {
                        text: qsTr("Engine: %1").arg(player.playbackState)
                        color: "#9CA3AF"
                        font.pixelSize: 12
                    }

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
                    anchors.margins: window.isCompact ? 14 : 24
                    spacing: 14

                    // Header row
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 10

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2

                            Label {
                                text: window.navItems[window.activeTab].label
                                color: "#F9FAFB"
                                font.pixelSize: 24
                                font.weight: Font.DemiBold
                            }

                            Label {
                                visible: window.activeTab === 0
                                text: player.libraryScanning
                                      ? qsTr("Scanning watched folders in background...")
                                      : qsTr("%1 songs • %2 albums • %3 artists")
                                            .arg(player.libraryTrackCount)
                                            .arg(player.libraryAlbumCount)
                                            .arg(player.libraryArtistCount)
                                color: player.libraryScanning ? "#60A5FA" : "#9CA3AF"
                                font.pixelSize: 12
                            }
                        }

                        Button {
                            visible: window.activeTab === 0
                            text: qsTr("Folders (%1)").arg(window.foldersModel.length)
                            checked: window.showFoldersPanel
                            checkable: true
                            onClicked: window.showFoldersPanel = !window.showFoldersPanel
                        }

                        Button {
                            visible: window.isCompact && window.activeTab === 0
                            text: qsTr("+ Folder")
                            highlighted: true
                            onClicked: folderDialog.open()
                        }

                        Button {
                            visible: window.isCompact
                            text: qsTr("Open")
                            onClicked: fileDialog.open()
                        }
                    }

                    // Inline error banner
                    Rectangle {
                        visible: player.errorMessage.length > 0
                        Layout.fillWidth: true
                        implicitHeight: errorRow.implicitHeight + 20
                        radius: 8
                        color: "#3B1820"
                        border.color: "#7F1D1D"
                        border.width: 1

                        RowLayout {
                            id: errorRow
                            anchors.fill: parent
                            anchors.margins: 10
                            spacing: 12

                            Label {
                                Layout.fillWidth: true
                                text: player.errorMessage
                                color: "#FECACA"
                                wrapMode: Text.Wrap
                            }

                            Button {
                                text: qsTr("Dismiss")
                                onClicked: player.clearError()
                            }
                        }
                    }

                    // Collapsible Watched Folders manager
                    Rectangle {
                        visible: window.activeTab === 0 && window.showFoldersPanel
                        Layout.fillWidth: true
                        implicitHeight: foldersCol.implicitHeight + 24
                        radius: 10
                        color: "#171920"
                        border.color: "#262A36"
                        border.width: 1

                        ColumnLayout {
                            id: foldersCol
                            anchors.fill: parent
                            anchors.margins: 12
                            spacing: 8

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8

                                Label {
                                    text: qsTr("Watched Music Folders")
                                    color: "#F3F4F6"
                                    font.pixelSize: 14
                                    font.weight: Font.DemiBold
                                    Layout.fillWidth: true
                                }

                                Button {
                                    text: qsTr("Rescan")
                                    enabled: !player.libraryScanning && window.foldersModel.length > 0
                                    onClicked: player.rescanLibrary()
                                }

                                Button {
                                    text: qsTr("Add Folder...")
                                    highlighted: true
                                    onClicked: folderDialog.open()
                                }
                            }

                            Label {
                                visible: window.foldersModel.length === 0
                                text: qsTr("No watched folders yet. Add one or more local folders to automatically index and watch for changes.")
                                color: "#9CA3AF"
                                font.pixelSize: 12
                                wrapMode: Text.Wrap
                                Layout.fillWidth: true
                            }

                            Repeater {
                                model: window.foldersModel
                                delegate: RowLayout {
                                    required property string modelData
                                    Layout.fillWidth: true
                                    spacing: 8

                                    Label {
                                        Layout.fillWidth: true
                                        text: modelData
                                        color: "#D1D5DB"
                                        font.pixelSize: 12
                                        elide: Text.ElideMiddle
                                    }

                                    Button {
                                        text: qsTr("Remove")
                                        onClicked: player.removeMusicFolder(modelData)
                                    }
                                }
                            }
                        }
                    }

                    // Library View (Songs / Albums / Artists)
                    ColumnLayout {
                        visible: window.activeTab === 0
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        spacing: 12

                        // Sub-navigation + active drill-down filter chip
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 8

                            Repeater {
                                model: [qsTr("Songs"), qsTr("Albums"), qsTr("Artists")]
                                delegate: Button {
                                    required property int index
                                    required property string modelData
                                    text: modelData
                                    highlighted: window.librarySubTab === index
                                    onClicked: window.librarySubTab = index
                                }
                            }

                            Item { Layout.fillWidth: true }

                            Rectangle {
                                visible: window.selectedArtistFilter.length > 0 || window.selectedAlbumFilter.length > 0
                                radius: 14
                                color: "#1E293B"
                                border.color: "#334155"
                                implicitWidth: filterRow.implicitWidth + 16
                                implicitHeight: filterRow.implicitHeight + 6

                                RowLayout {
                                    id: filterRow
                                    anchors.centerIn: parent
                                    spacing: 8

                                    Label {
                                        text: window.selectedAlbumFilter.length > 0
                                              ? qsTr("Album: %1").arg(window.selectedAlbumFilter)
                                              : qsTr("Artist: %1").arg(window.selectedArtistFilter)
                                        color: "#93C5FD"
                                        font.pixelSize: 12
                                    }

                                    ToolButton {
                                        text: "×"
                                        implicitWidth: 24
                                        implicitHeight: 24
                                        onClicked: window.clearLibraryFilters()
                                    }
                                }
                            }
                        }

                        // Empty library onboarding state
                        Rectangle {
                            visible: player.libraryTrackCount === 0
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            radius: 12
                            color: "#171920"
                            border.color: "#262A36"
                            border.width: 1

                            ColumnLayout {
                                anchors.centerIn: parent
                                width: Math.min(parent.width - 48, 460)
                                spacing: 12

                                Label {
                                    Layout.alignment: Qt.AlignHCenter
                                    text: player.libraryScanning
                                          ? qsTr("Scanning your music library...")
                                          : qsTr("Your local music library is empty")
                                    color: "#F9FAFB"
                                    font.pixelSize: 18
                                    font.weight: Font.DemiBold
                                    horizontalAlignment: Text.AlignHCenter
                                    wrapMode: Text.Wrap
                                    Layout.fillWidth: true
                                }

                                Label {
                                    Layout.alignment: Qt.AlignHCenter
                                    text: qsTr("Add one or more music folders to recursively scan ID3/Vorbis/MP4 tags, cache album art thumbnails, and watch for new or edited tracks automatically — or drop a single file onto this window.")
                                    color: "#9CA3AF"
                                    font.pixelSize: 13
                                    horizontalAlignment: Text.AlignHCenter
                                    wrapMode: Text.Wrap
                                    Layout.fillWidth: true
                                }

                                RowLayout {
                                    Layout.alignment: Qt.AlignHCenter
                                    spacing: 10

                                    Button {
                                        text: qsTr("Add Music Folder...")
                                        highlighted: true
                                        onClicked: folderDialog.open()
                                    }

                                    Button {
                                        text: qsTr("Open Single File...")
                                        onClicked: fileDialog.open()
                                    }
                                }
                            }
                        }

                        // SONGS LIST VIEW
                        ListView {
                            visible: player.libraryTrackCount > 0 && window.librarySubTab === 0
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            clip: true
                            spacing: 4
                            model: window.songsModel
                            ScrollBar.vertical: ScrollBar {}

                        delegate: Rectangle {
                            required property int index
                            required property var modelData
                            width: ListView.view.width
                            height: 56
                            radius: 8
                            readonly property bool isCurrent: player.currentFilePath === modelData.absolutePath
                            color: isCurrent ? "#1E293B" : (songMouse.containsMouse ? "#1A1D26" : "#15171E")
                            border.color: isCurrent ? "#3B82F6" : "transparent"
                            border.width: 1

                            MouseArea {
                                id: songMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: window.playFilteredSongsAt(index)
                            }

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 10
                                anchors.rightMargin: 8
                                spacing: 10

                                // Artwork thumbnail
                                Rectangle {
                                    Layout.preferredWidth: 40
                                    Layout.preferredHeight: 40
                                    radius: 6
                                    color: "#222634"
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
                                        text: "♪"
                                        color: "#6B7280"
                                        font.pixelSize: 18
                                    }
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2

                                    Label {
                                        Layout.fillWidth: true
                                        text: modelData.title
                                        color: isCurrent ? "#93C5FD" : "#F9FAFB"
                                        font.pixelSize: 14
                                        font.weight: isCurrent ? Font.DemiBold : Font.Medium
                                        elide: Text.ElideRight
                                    }

                                    Label {
                                        Layout.fillWidth: true
                                        text: qsTr("%1 • %2").arg(modelData.artist).arg(modelData.album)
                                        color: "#9CA3AF"
                                        font.pixelSize: 12
                                        elide: Text.ElideRight
                                    }
                                }

                                Rectangle {
                                    visible: !window.isCompact
                                    radius: 4
                                    color: modelData.lossless ? "#1E3A5F" : "#232736"
                                    implicitWidth: fmtLbl.implicitWidth + 12
                                    implicitHeight: fmtLbl.implicitHeight + 6

                                    Label {
                                        id: fmtLbl
                                        anchors.centerIn: parent
                                        text: modelData.format
                                        color: modelData.lossless ? "#60A5FA" : "#93C5FD"
                                        font.pixelSize: 11
                                        font.weight: Font.Medium
                                    }
                                }

                                Label {
                                    text: window.formatTime(modelData.durationSecs)
                                    color: "#9CA3AF"
                                    font.pixelSize: 12
                                    font.family: "monospace"
                                    horizontalAlignment: Text.AlignRight
                                    Layout.preferredWidth: 44
                                }

                                ToolButton {
                                    visible: !window.isCompact
                                    text: "Next"
                                    implicitHeight: 28
                                    ToolTip.visible: hovered
                                    ToolTip.text: qsTr("Play Next")
                                    onClicked: player.playNext(modelData.id)
                                }

                                ToolButton {
                                    text: "+Q"
                                    implicitHeight: 28
                                    ToolTip.visible: hovered
                                    ToolTip.text: qsTr("Add to Up Next Queue")
                                    onClicked: player.addToQueue(modelData.id)
                                }

                                ToolButton {
                                    text: "+Pl"
                                    implicitHeight: 28
                                    ToolTip.visible: hovered
                                    ToolTip.text: qsTr("Add to Virtual Playlist")
                                    onClicked: window.openAddTrackToPlaylistDialog(modelData.id, modelData.title)
                                }
                            }
                        }
                        }

                        // ALBUMS GRID VIEW
                        GridView {
                            visible: player.libraryTrackCount > 0 && window.librarySubTab === 1
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            clip: true
                            cellWidth: window.isCompact ? Math.floor(width / 2) : 184
                            cellHeight: 236
                            model: window.albumsModel
                            ScrollBar.vertical: ScrollBar {}

                            delegate: Item {
                                required property var modelData
                                width: GridView.view.cellWidth
                                height: GridView.view.cellHeight

                                Rectangle {
                                    anchors.fill: parent
                                    anchors.margins: 6
                                    radius: 10
                                    color: albumMouse.containsMouse ? "#1E222E" : "#171920"
                                    border.color: "#262A36"
                                    border.width: 1

                                    MouseArea {
                                        id: albumMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            window.selectedAlbumFilter = modelData.album
                                            window.librarySubTab = 0
                                            window.refreshLibraryModels()
                                        }
                                    }

                                    ColumnLayout {
                                        anchors.fill: parent
                                        anchors.margins: 10
                                        spacing: 6

                                        Rectangle {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 140
                                            radius: 8
                                            color: "#232736"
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
                                                text: "♫"
                                                color: "#6B7280"
                                                font.pixelSize: 36
                                            }
                                        }

                                        Label {
                                            Layout.fillWidth: true
                                            text: modelData.album
                                            color: "#F9FAFB"
                                            font.pixelSize: 13
                                            font.weight: Font.DemiBold
                                            elide: Text.ElideRight
                                        }

                                        Label {
                                            Layout.fillWidth: true
                                            text: modelData.artist
                                            color: "#9CA3AF"
                                            font.pixelSize: 12
                                            elide: Text.ElideRight
                                        }

                                        Label {
                                            Layout.fillWidth: true
                                            text: modelData.year
                                                  ? qsTr("%1 • %2 tracks").arg(modelData.year).arg(modelData.trackCount)
                                                  : qsTr("%1 tracks").arg(modelData.trackCount)
                                            color: "#6B7280"
                                            font.pixelSize: 11
                                            elide: Text.ElideRight
                                        }
                                    }
                                }
                            }
                        }

                        // ARTISTS LIST VIEW
                        ListView {
                            visible: player.libraryTrackCount > 0 && window.librarySubTab === 2
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            clip: true
                            spacing: 6
                            model: window.artistsModel
                            ScrollBar.vertical: ScrollBar {}

                            delegate: Rectangle {
                                required property var modelData
                                width: ListView.view.width
                                height: 60
                                radius: 8
                                color: artistMouse.containsMouse ? "#1E222E" : "#171920"
                                border.color: "#262A36"
                                border.width: 1

                                MouseArea {
                                    id: artistMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        window.selectedArtistFilter = modelData.artist
                                        window.selectedAlbumFilter = ""
                                        window.librarySubTab = 0
                                        window.refreshLibraryModels()
                                    }
                                }

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 12
                                    anchors.rightMargin: 14
                                    spacing: 12

                                    Rectangle {
                                        Layout.preferredWidth: 42
                                        Layout.preferredHeight: 42
                                        radius: 21
                                        color: "#232736"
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
                                            text: modelData.artist.length > 0 ? modelData.artist.charAt(0).toUpperCase() : "?"
                                            color: "#93C5FD"
                                            font.pixelSize: 16
                                            font.weight: Font.DemiBold
                                        }
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 2

                                        Label {
                                            Layout.fillWidth: true
                                            text: modelData.artist
                                            color: "#F9FAFB"
                                            font.pixelSize: 14
                                            font.weight: Font.DemiBold
                                            elide: Text.ElideRight
                                        }

                                        Label {
                                            Layout.fillWidth: true
                                            text: qsTr("%1 albums • %2 songs")
                                                  .arg(modelData.albumCount)
                                                  .arg(modelData.trackCount)
                                            color: "#9CA3AF"
                                            font.pixelSize: 12
                                        }
                                    }

                                    Label {
                                        text: window.formatTime(modelData.totalDurationSecs)
                                        color: "#9CA3AF"
                                        font.pixelSize: 12
                                        font.family: "monospace"
                                    }
                                }
                            }
                        }
                    }

                    // Virtual Playlists Tab (Milestone 3)
                    PlaylistsView {
                        id: playlistsView
                        visible: window.activeTab === 1
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        player: player
                        isCompact: window.isCompact
                        playlistsModel: window.playlistsModel
                        songsModel: window.songsModel
                        formatTimeFn: window.formatTime

                        onRequestRefreshPlaylists: window.refreshPlaylistsModel()
                        onRequestImportM3u: importM3uDialog.open()
                        onRequestExportM3u: function(playlistId, playlistName) {
                            window.pendingExportPlaylistId = playlistId
                            exportM3uDialog.open()
                        }
                    }

                    // Instant Search Tab (Milestone 3)
                    SearchView {
                        id: searchView
                        visible: window.activeTab === 2
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        player: player
                        isCompact: window.isCompact
                        formatTimeFn: window.formatTime

                        onOpenArtist: function(artist) {
                            window.selectedArtistFilter = artist
                            window.selectedAlbumFilter = ""
                            window.librarySubTab = 0
                            window.activeTab = 0
                            window.refreshLibraryModels()
                        }
                        onOpenAlbum: function(album) {
                            window.selectedArtistFilter = ""
                            window.selectedAlbumFilter = album
                            window.librarySubTab = 0
                            window.activeTab = 0
                            window.refreshLibraryModels()
                        }
                        onOpenPlaylist: function(playlistId) {
                            window.activeTab = 1
                            playlistsView.selectPlaylist(playlistId)
                        }
                        onRequestAddTrackToPlaylist: function(trackId, trackTitle) {
                            window.openAddTrackToPlaylistDialog(trackId, trackTitle)
                        }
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

                    Item {
                        visible: window.activeTab === 3
                        Layout.fillHeight: true
                    }
                }
            }

            // Interactive Playback Queue side panel (desktop)
            QueuePanel {
                visible: window.showQueuePanel && !window.isCompact
                Layout.preferredWidth: 320
                Layout.fillHeight: true
                player: player
                queueState: window.queueState
                formatTimeFn: window.formatTime
                onCloseRequested: window.showQueuePanel = false
            }
        }

        // Now Playing bar with artwork thumbnail, scrubber, transport controls, speed, and volume
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: nowPlayingCol.implicitHeight + 20
            color: "#1B1E27"

            Rectangle {
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                height: 1
                color: "#262A36"
            }

            ColumnLayout {
                id: nowPlayingCol
                anchors.fill: parent
                anchors.leftMargin: 16
                anchors.rightMargin: 16
                anchors.topMargin: 10
                anchors.bottomMargin: 10
                spacing: 6

                // Progress / scrubbing bar
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 10

                    Label {
                        text: window.formatTime(scrubber.pressed ? scrubber.value : player.positionSecs)
                        color: "#D1D5DB"
                        font.pixelSize: 12
                        font.family: "monospace"
                        Layout.preferredWidth: 48
                    }

                    Slider {
                        id: scrubber
                        Layout.fillWidth: true
                        enabled: player.hasTrack && player.durationSecs > 0
                        from: 0
                        to: Math.max(player.durationSecs, 0.01)
                        value: 0

                        Connections {
                            target: player
                            function onPositionSecsChanged() {
                                if (!scrubber.pressed) {
                                    scrubber.value = player.positionSecs
                                }
                            }
                        }

                        onPressedChanged: {
                            if (!pressed && enabled) {
                                player.seekTo(value)
                            }
                        }
                        onMoved: {
                            if (!pressed && enabled) {
                                player.seekTo(value)
                            }
                        }
                    }

                    Label {
                        text: window.formatTime(player.durationSecs)
                        color: "#9CA3AF"
                        font.pixelSize: 12
                        font.family: "monospace"
                        horizontalAlignment: Text.AlignRight
                        Layout.preferredWidth: 48
                    }
                }

                // Transport & audio controls row
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 10

                    // Current track album art thumbnail
                    Rectangle {
                        Layout.preferredWidth: 44
                        Layout.preferredHeight: 44
                        radius: 6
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
                            color: "#6B7280"
                            font.pixelSize: 20
                        }
                    }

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
                            text: player.hasTrack
                                  ? qsTr("%1 • %2").arg(player.currentArtist).arg(window.formatAudioSpec(player.currentFormat, player.sampleRate, player.channels))
                                  : player.currentArtist
                            color: "#9CA3AF"
                            font.pixelSize: 12
                            elide: Text.ElideRight
                            Layout.fillWidth: true
                        }
                    }

                    // Playback speed selector
                    ComboBox {
                        visible: !window.isCompact
                        Layout.preferredWidth: 84
                        model: ["0.5x", "0.75x", "1.0x", "1.25x", "1.5x", "2.0x"]
                        currentIndex: {
                            for (var i = 0; i < window.speedOptions.length; i++) {
                                if (Math.abs(window.speedOptions[i] - player.playbackSpeed) < 0.02)
                                    return i
                            }
                            return 2
                        }
                        onActivated: function(idx) {
                            player.applyPlaybackSpeed(window.speedOptions[idx])
                        }
                    }

                    Button {
                        visible: window.isCompact
                        text: player.playbackSpeed.toFixed(2).replace(/\.?0+$/, "") + "x"
                        onClicked: window.cycleSpeed()
                    }

                    // Volume controls
                    RowLayout {
                        visible: !window.isCompact
                        spacing: 6

                        Button {
                            text: player.volume <= 0.001 ? qsTr("Muted") : qsTr("Vol")
                            onClicked: {
                                if (player.volume > 0.001) {
                                    window.lastNonZeroVolume = player.volume
                                    player.applyVolume(0.0)
                                } else {
                                    player.applyVolume(window.lastNonZeroVolume > 0.05 ? window.lastNonZeroVolume : 1.0)
                                }
                            }
                        }

                        Slider {
                            id: volumeSlider
                            Layout.preferredWidth: 96
                            from: 0.0
                            to: 1.0
                            value: 1.0

                            Connections {
                                target: player
                                function onVolumeChanged() {
                                    if (!volumeSlider.pressed) {
                                        volumeSlider.value = player.volume
                                    }
                                }
                            }

                            onMoved: {
                                if (value > 0.001) {
                                    window.lastNonZeroVolume = value
                                }
                                player.applyVolume(value)
                            }
                        }
                    }

                    Button {
                        visible: !window.isCompact
                        text: qsTr("Shuffle: %1").arg(player.shuffleMode)
                        highlighted: player.shuffleMode !== "Off"
                        onClicked: player.cycleShuffleMode()
                    }

                    Button {
                        visible: !window.isCompact
                        text: qsTr("Repeat: %1").arg(player.repeatMode)
                        highlighted: player.repeatMode !== "Off"
                        onClicked: player.cycleRepeatMode()
                    }

                    Button {
                        text: player.queueCount > 0 ? qsTr("Queue (%1)").arg(player.queueCount) : qsTr("Queue")
                        highlighted: window.showQueuePanel
                        onClicked: {
                            window.showQueuePanel = !window.showQueuePanel
                            if (window.showQueuePanel) {
                                window.refreshQueueState()
                            }
                        }
                    }

                    Button {
                        text: "⏮"
                        enabled: player.canGoPrevious || player.hasTrack
                        ToolTip.visible: hovered
                        ToolTip.text: qsTr("Previous Track")
                        onClicked: player.previousTrack()
                    }

                    Button {
                        text: player.playing ? qsTr("Pause") : qsTr("Play")
                        highlighted: true
                        enabled: player.hasTrack
                        onClicked: player.togglePlayback()
                    }

                    Button {
                        text: "⏭"
                        enabled: player.canGoNext
                        ToolTip.visible: hovered
                        ToolTip.text: qsTr("Next Track")
                        onClicked: player.nextTrack()
                    }

                    Button {
                        visible: !window.isCompact
                        text: qsTr("Stop")
                        enabled: player.hasTrack && player.playbackState !== "Stopped"
                        onClicked: player.stop()
                    }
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

    // Compact / mobile overlay drawer for interactive Playback Queue
    Drawer {
        id: compactQueueDrawer
        edge: Qt.RightEdge
        width: Math.min(window.width * 0.9, 340)
        height: window.height
        visible: window.isCompact && window.showQueuePanel
        onClosed: {
            if (window.isCompact) {
                window.showQueuePanel = false
            }
        }

        QueuePanel {
            anchors.fill: parent
            player: player
            queueState: window.queueState
            formatTimeFn: window.formatTime
            onCloseRequested: window.showQueuePanel = false
        }
    }
}
