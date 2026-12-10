import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import Qt.labs.platform as Platform
import Music.Player

ApplicationWindow {
    id: window
    width: 1180
    height: 760
    minimumWidth: 360
    minimumHeight: 560
    visible: true
    title: player.hasTrack ? qsTr("%1 — MusicPlayer").arg(player.currentTitle) : qsTr("MusicPlayer")
    color: theme.bgWindow

    palette.window: theme.bgWindow
    palette.windowText: theme.textPrimary
    palette.base: theme.controlBase
    palette.alternateBase: theme.bgRowAlt
    palette.text: theme.textPrimary
    palette.button: theme.controlButton
    palette.buttonText: theme.textPrimary
    palette.highlight: theme.accent
    palette.highlightedText: theme.textOnAccent
    palette.placeholderText: theme.textMuted
    palette.mid: theme.borderSubtle

    ThemePalette {
        id: theme
        mode: player.themeMode
    }

    readonly property bool isCompact: width < 720
    readonly property bool useNativeMenuBar: Qt.platform.os === "osx"
    property int activeTab: 0
    property int librarySubTab: 0 // 0 = Songs, 1 = Albums, 2 = Artists
    property string selectedArtistFilter: ""
    property string selectedAlbumFilter: ""
    property bool showQueuePanel: false
    property bool showFullScreenPlayer: false
    property real lastNonZeroVolume: 1.0

    property var songsModel: []
    property var albumsModel: []
    property var artistsModel: []
    property var foldersModel: []
    property var playlistsModel: []
    property var queueState: ({ current: null, upNext: [], upcoming: [] })
    property var waveformPeaks: []

    property string pendingExportPlaylistId: ""
    property string pendingAddTrackId: ""
    property string pendingAddTrackTitle: ""

    readonly property var speedOptions: [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
    readonly property var navItems: [
        { label: qsTr("Library"), shortLabel: qsTr("Library"), icon: "♫" },
        { label: qsTr("Playlists"), shortLabel: qsTr("Playlists"), icon: "☰" },
        { label: qsTr("Search"), shortLabel: qsTr("Search"), icon: "⌕" },
        { label: qsTr("Equalizer"), shortLabel: qsTr("EQ"), icon: "≡" }
    ]
    readonly property var themeOptions: [
        { key: "dark", label: qsTr("Dark") },
        { key: "light", label: qsTr("Light") },
        { key: "oled-black", label: qsTr("OLED") }
    ]

    readonly property bool textInputFocused: window.activeFocusItem instanceof TextInput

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

    function toggleMute() {
        if (player.volume > 0.001) {
            window.lastNonZeroVolume = player.volume
            player.applyVolume(0.0)
        } else {
            player.applyVolume(window.lastNonZeroVolume > 0.05 ? window.lastNonZeroVolume : 1.0)
        }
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

    function refreshWaveformPeaks() {
        try {
            waveformPeaks = JSON.parse(player.waveformPeaksJson())
        } catch (err) {
            waveformPeaks = []
        }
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
        onWaveformRevisionChanged: window.refreshWaveformPeaks()
        onRaiseWindowRequested: {
            window.show()
            window.raise()
            window.requestActivate()
        }
    }

    Component.onCompleted: {
        volumeSlider.value = player.volume
        refreshLibraryModels()
        refreshWaveformPeaks()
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

    // Lightweight poll for off-thread scans, watcher updates, waveforms, and OS media keys when paused.
    Timer {
        id: idleSyncTimer
        interval: 160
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

    ShortcutsDialog {
        id: shortcutsDialog
        theme: theme
    }

    SettingsDialog {
        id: settingsDialog
        player: player
        theme: theme
        foldersModel: window.foldersModel
        themeOptions: window.themeOptions
        onRequestAddFolder: folderDialog.open()
        onRequestOpenFile: fileDialog.open()
        onRequestOpenShortcuts: shortcutsDialog.open()
    }

    // Native macOS system menu bar
    Loader {
        id: nativeMenuBarLoader
        property var targetWindow: window
        active: window.useNativeMenuBar
        sourceComponent: Component {
            Platform.MenuBar {
                window: nativeMenuBarLoader.targetWindow

                Platform.Menu {
                    title: qsTr("File")

                    Platform.MenuItem {
                        text: qsTr("Settings...")
                        role: Platform.MenuItem.PreferencesRole
                        shortcut: StandardKey.Preferences
                        onTriggered: settingsDialog.open()
                    }

                    Platform.MenuItem {
                        text: qsTr("Open Audio File...")
                        shortcut: StandardKey.Open
                        onTriggered: fileDialog.open()
                    }

                    Platform.MenuItem {
                        text: qsTr("Add Music Folder...")
                        shortcut: "Ctrl+Shift+O"
                        onTriggered: folderDialog.open()
                    }

                    Platform.MenuSeparator {}

                    Platform.MenuItem {
                        text: qsTr("Import Playlist (M3U)...")
                        onTriggered: importM3uDialog.open()
                    }

                    Platform.MenuItem {
                        text: qsTr("Rescan Library")
                        enabled: !player.libraryScanning && window.foldersModel.length > 0
                        onTriggered: player.rescanLibrary()
                    }
                }

                Platform.Menu {
                    title: qsTr("View")

                    Platform.MenuItem {
                        text: qsTr("Library")
                        shortcut: "Ctrl+1"
                        checkable: true
                        checked: window.activeTab === 0
                        onTriggered: { window.showFullScreenPlayer = false; window.activeTab = 0 }
                    }

                    Platform.MenuItem {
                        text: qsTr("Playlists")
                        shortcut: "Ctrl+2"
                        checkable: true
                        checked: window.activeTab === 1
                        onTriggered: { window.showFullScreenPlayer = false; window.activeTab = 1 }
                    }

                    Platform.MenuItem {
                        text: qsTr("Search")
                        shortcut: "Ctrl+3"
                        checkable: true
                        checked: window.activeTab === 2
                        onTriggered: { window.showFullScreenPlayer = false; window.activeTab = 2; searchView.focusInput() }
                    }

                    Platform.MenuItem {
                        text: qsTr("Equalizer")
                        shortcut: "Ctrl+4"
                        checkable: true
                        checked: window.activeTab === 3
                        onTriggered: { window.showFullScreenPlayer = false; window.activeTab = 3 }
                    }

                    Platform.MenuSeparator {}

                    Platform.MenuItem {
                        text: qsTr("Playback Queue")
                        checkable: true
                        checked: window.showQueuePanel
                        onTriggered: {
                            window.showQueuePanel = !window.showQueuePanel
                            if (window.showQueuePanel) window.refreshQueueState()
                        }
                    }

                    Platform.MenuSeparator {}

                    Platform.Menu {
                        title: qsTr("Theme")

                        Platform.MenuItem {
                            text: qsTr("Dark")
                            checkable: true
                            checked: player.themeMode === "dark"
                            onTriggered: player.applyThemeMode("dark")
                        }

                        Platform.MenuItem {
                            text: qsTr("Light")
                            checkable: true
                            checked: player.themeMode === "light"
                            onTriggered: player.applyThemeMode("light")
                        }

                        Platform.MenuItem {
                            text: qsTr("OLED")
                            checkable: true
                            checked: player.themeMode === "oled-black"
                            onTriggered: player.applyThemeMode("oled-black")
                        }

                        Platform.MenuSeparator {}

                        Platform.MenuItem {
                            text: qsTr("Cycle Theme")
                            shortcut: "Ctrl+Shift+T"
                            onTriggered: player.cycleThemeMode()
                        }
                    }
                }

                Platform.Menu {
                    title: qsTr("Help")

                    Platform.MenuItem {
                        text: qsTr("Keyboard Shortcuts...")
                        onTriggered: shortcutsDialog.open()
                    }
                }
            }
        }
    }

    // In-window desktop menu bar for non-macOS platforms
    menuBar: MenuBar {
        visible: !window.useNativeMenuBar && !window.isCompact
        height: visible ? implicitHeight : 0

        Menu {
            title: qsTr("&File")

            MenuItem {
                text: qsTr("Open Audio File...")
                onTriggered: fileDialog.open()
            }

            MenuItem {
                text: qsTr("Add Music Folder...")
                onTriggered: folderDialog.open()
            }

            MenuSeparator {}

            MenuItem {
                text: qsTr("Import Playlist (M3U)...")
                onTriggered: importM3uDialog.open()
            }

            MenuItem {
                text: qsTr("Rescan Library")
                enabled: !player.libraryScanning && window.foldersModel.length > 0
                onTriggered: player.rescanLibrary()
            }

            MenuSeparator {}

            MenuItem {
                text: qsTr("Settings...")
                onTriggered: settingsDialog.open()
            }
        }

        Menu {
            title: qsTr("&View")

            MenuItem {
                text: qsTr("Playback Queue")
                checkable: true
                checked: window.showQueuePanel
                onTriggered: {
                    window.showQueuePanel = !window.showQueuePanel
                    if (window.showQueuePanel) window.refreshQueueState()
                }
            }

            MenuSeparator {}

            Menu {
                title: qsTr("Theme")

                MenuItem {
                    text: qsTr("Dark")
                    checkable: true
                    checked: player.themeMode === "dark"
                    onTriggered: player.applyThemeMode("dark")
                }

                MenuItem {
                    text: qsTr("Light")
                    checkable: true
                    checked: player.themeMode === "light"
                    onTriggered: player.applyThemeMode("light")
                }

                MenuItem {
                    text: qsTr("OLED")
                    checkable: true
                    checked: player.themeMode === "oled-black"
                    onTriggered: player.applyThemeMode("oled-black")
                }
            }
        }

        Menu {
            id: nonMacWindowMenu
            title: qsTr("&Window")

            readonly property bool canManageGeometry: window.visibility !== Window.FullScreen && window.visibility !== Window.Minimized

            MenuItem {
                text: qsTr("&Minimize")
                enabled: nonMacWindowMenu.canManageGeometry
                onTriggered: window.showMinimized()
            }

            MenuItem {
                text: qsTr("&Zoom")
                enabled: nonMacWindowMenu.canManageGeometry
                onTriggered: {
                    if (window.visibility === Window.Maximized)
                        window.showNormal()
                    else
                        window.showMaximized()
                }
            }

            MenuItem {
                text: qsTr("&Fill")
                enabled: nonMacWindowMenu.canManageGeometry
                onTriggered: {
                    var s = window.screen
                    if (!s || s.desktopAvailableWidth <= 0 || s.desktopAvailableHeight <= 0)
                        return
                    if (window.visibility === Window.Maximized)
                        window.showNormal()
                    window.x = s.virtualX
                    window.y = s.virtualY
                    window.width = s.desktopAvailableWidth
                    window.height = s.desktopAvailableHeight
                }
            }

            MenuItem {
                text: qsTr("&Center")
                enabled: nonMacWindowMenu.canManageGeometry
                onTriggered: {
                    var s = window.screen
                    if (!s || s.desktopAvailableWidth <= 0 || s.desktopAvailableHeight <= 0)
                        return
                    if (window.visibility === Window.Maximized)
                        window.showNormal()
                    window.x = s.virtualX + Math.round((s.desktopAvailableWidth - window.width) / 2)
                    window.y = s.virtualY + Math.round((s.desktopAvailableHeight - window.height) / 2)
                }
            }

            MenuSeparator {}

            MenuItem {
                text: qsTr("&Bring All to Front")
                onTriggered: {
                    window.raise()
                    window.requestActivate()
                }
            }
        }

        Menu {
            title: qsTr("&Help")

            MenuItem {
                text: qsTr("Keyboard Shortcuts...")
                onTriggered: shortcutsDialog.open()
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
                color: theme.textAccent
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
                    Accessible.role: Accessible.EditableText
                    Accessible.name: qsTr("New playlist name")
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

    // -------------------------------------------------------------------------
    // Desktop Keyboard Shortcuts & Hardware Media Keys Fallback
    // -------------------------------------------------------------------------
    Shortcut {
        sequence: "Space"
        enabled: !window.textInputFocused
        onActivated: {
            if (player.hasTrack) player.togglePlayback()
        }
    }
    Shortcut {
        sequences: [StandardKey.Preferences]
        enabled: !window.useNativeMenuBar
        onActivated: settingsDialog.open()
    }
    Shortcut {
        sequences: [StandardKey.Open]
        enabled: !window.useNativeMenuBar
        onActivated: fileDialog.open()
    }
    Shortcut {
        sequence: "Ctrl+Shift+O"
        enabled: !window.useNativeMenuBar
        onActivated: folderDialog.open()
    }
    Shortcut {
        sequences: [StandardKey.Find]
        onActivated: {
            window.showFullScreenPlayer = false
            window.activeTab = 2
            searchView.focusInput()
        }
    }
    Shortcut {
        sequence: "Right"
        enabled: !window.textInputFocused && player.hasTrack
        onActivated: player.seekRelative(5.0)
    }
    Shortcut {
        sequence: "Left"
        enabled: !window.textInputFocused && player.hasTrack
        onActivated: player.seekRelative(-5.0)
    }
    Shortcut {
        sequence: "Shift+Right"
        enabled: !window.textInputFocused && player.hasTrack
        onActivated: player.seekRelative(15.0)
    }
    Shortcut {
        sequence: "Shift+Left"
        enabled: !window.textInputFocused && player.hasTrack
        onActivated: player.seekRelative(-15.0)
    }
    Shortcut {
        sequence: "Ctrl+Right"
        onActivated: player.nextTrack()
    }
    Shortcut {
        sequence: "Ctrl+Left"
        onActivated: player.previousTrack()
    }
    Shortcut {
        sequence: "Ctrl+Up"
        onActivated: player.adjustVolume(0.05)
    }
    Shortcut {
        sequence: "Ctrl+Down"
        onActivated: player.adjustVolume(-0.05)
    }
    Shortcut {
        sequence: "M"
        enabled: !window.textInputFocused
        onActivated: window.toggleMute()
    }
    Shortcut {
        sequence: "S"
        enabled: !window.textInputFocused
        onActivated: player.cycleShuffleMode()
    }
    Shortcut {
        sequence: "R"
        enabled: !window.textInputFocused
        onActivated: player.cycleRepeatMode()
    }
    Shortcut {
        sequence: "Q"
        enabled: !window.textInputFocused
        onActivated: {
            window.showQueuePanel = !window.showQueuePanel
            if (window.showQueuePanel) window.refreshQueueState()
        }
    }
    Shortcut {
        sequence: "Ctrl+1"
        enabled: !window.useNativeMenuBar
        onActivated: { window.showFullScreenPlayer = false; window.activeTab = 0 }
    }
    Shortcut {
        sequence: "Ctrl+2"
        enabled: !window.useNativeMenuBar
        onActivated: { window.showFullScreenPlayer = false; window.activeTab = 1 }
    }
    Shortcut {
        sequence: "Ctrl+3"
        enabled: !window.useNativeMenuBar
        onActivated: { window.showFullScreenPlayer = false; window.activeTab = 2; searchView.focusInput() }
    }
    Shortcut {
        sequence: "Ctrl+4"
        enabled: !window.useNativeMenuBar
        onActivated: { window.showFullScreenPlayer = false; window.activeTab = 3 }
    }
    Shortcut {
        sequence: "Ctrl+Shift+T"
        enabled: !window.useNativeMenuBar
        onActivated: player.cycleThemeMode()
    }
    Shortcut {
        sequence: "?"
        enabled: !window.textInputFocused
        onActivated: shortcutsDialog.open()
    }
    Shortcut {
        sequence: "Escape"
        onActivated: {
            if (window.showFullScreenPlayer) {
                window.showFullScreenPlayer = false
            } else if (window.showQueuePanel) {
                window.showQueuePanel = false
            }
        }
    }
    // Hardware Media Key Qt Fallbacks (in addition to native OS MediaControls)
    Shortcut {
        sequence: Qt.Key_MediaPlay
        onActivated: player.play()
    }
    Shortcut {
        sequence: Qt.Key_MediaPause
        onActivated: player.pause()
    }
    Shortcut {
        sequence: Qt.Key_MediaTogglePlayPause
        onActivated: player.togglePlayback()
    }
    Shortcut {
        sequence: Qt.Key_MediaNext
        onActivated: player.nextTrack()
    }
    Shortcut {
        sequence: Qt.Key_MediaPrevious
        onActivated: player.previousTrack()
    }
    Shortcut {
        sequence: Qt.Key_MediaStop
        onActivated: player.stop()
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

            // Desktop persistent multi-pane sidebar
            Rectangle {
                visible: !window.isCompact
                Layout.preferredWidth: 232
                Layout.fillHeight: true
                color: theme.bgSidebar

                Accessible.role: Accessible.Pane
                Accessible.name: qsTr("Navigation sidebar")

                Rectangle {
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    anchors.right: parent.right
                    width: 1
                    color: theme.borderSubtle
                }

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 16
                    spacing: 8

                    Label {
                        text: qsTr("MusicPlayer")
                        color: theme.textPrimary
                        font.pixelSize: 19
                        font.weight: Font.Bold
                        Layout.bottomMargin: 8
                    }

                    Repeater {
                        model: window.navItems
                        delegate: ItemDelegate {
                            required property int index
                            required property var modelData
                            Layout.fillWidth: true
                            text: modelData.icon + "  " + modelData.label
                            highlighted: window.activeTab === index
                            Accessible.role: Accessible.PageTab
                            Accessible.name: modelData.label
                            Accessible.checked: window.activeTab === index
                            onClicked: window.activeTab = index
                        }
                    }

                    Item { Layout.fillHeight: true }

                    Rectangle {
                        Layout.fillWidth: true
                        height: 1
                        color: theme.borderSubtle
                        Layout.topMargin: 4
                        Layout.bottomMargin: 4
                    }

                    Label {
                        text: player.libraryScanning
                              ? (player.libraryScanTotal > 0
                                 ? qsTr("Scanning %1 / %2...").arg(player.libraryScanProcessed).arg(player.libraryScanTotal)
                                 : qsTr("Scanning library..."))
                              : qsTr("%1 songs • %2 albums").arg(player.libraryTrackCount).arg(player.libraryAlbumCount)
                        color: player.libraryScanning ? theme.accentBright : theme.textSecondary
                        font.pixelSize: 12
                    }

                    Label {
                        text: qsTr("Engine: %1").arg(player.playbackState)
                        color: theme.textSecondary
                        font.pixelSize: 12
                    }

                    Label {
                        text: player.eqBypassed
                              ? qsTr("EQ: Bypassed")
                              : (player.eqModified
                                 ? qsTr("EQ: %1*").arg(player.activeEqPreset)
                                 : qsTr("EQ: %1").arg(player.activeEqPreset))
                        color: player.eqBypassed ? theme.textMuted : theme.textSecondary
                        font.pixelSize: 12
                    }
                }
            }

            // Main content area
            Rectangle {
                Layout.fillWidth: true
                Layout.fillHeight: true
                color: theme.bgWindow

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: window.isCompact ? 12 : 22
                    spacing: 12

                    // Header row
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 8

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2

                            Label {
                                text: window.navItems[window.activeTab].label
                                color: theme.textPrimary
                                font.pixelSize: window.isCompact ? 20 : 24
                                font.weight: Font.DemiBold
                                Accessible.role: Accessible.Heading
                            }

                            Label {
                                visible: window.activeTab === 0
                                text: player.libraryScanning
                                      ? (player.libraryScanTotal > 0
                                         ? qsTr("Scanning (%1 / %2 files) • %3 songs • %4 albums • %5 artists")
                                               .arg(player.libraryScanProcessed)
                                               .arg(player.libraryScanTotal)
                                               .arg(player.libraryTrackCount)
                                               .arg(player.libraryAlbumCount)
                                               .arg(player.libraryArtistCount)
                                         : qsTr("Scanning watched folders in background..."))
                                      : qsTr("%1 songs • %2 albums • %3 artists")
                                            .arg(player.libraryTrackCount)
                                            .arg(player.libraryAlbumCount)
                                            .arg(player.libraryArtistCount)
                                color: player.libraryScanning ? theme.accentBright : theme.textSecondary
                                font.pixelSize: 12
                            }
                        }

                        ToolButton {
                            visible: window.isCompact
                            text: player.queueCount > 0 ? qsTr("Q(%1)").arg(player.queueCount) : qsTr("Q")
                            implicitHeight: 40
                            Accessible.role: Accessible.Button
                            Accessible.name: qsTr("Open playback queue")
                            onClicked: {
                                window.showQueuePanel = !window.showQueuePanel
                                if (window.showQueuePanel) window.refreshQueueState()
                            }
                        }

                        ToolButton {
                            visible: window.isCompact
                            text: "⚙"
                            implicitWidth: 40
                            implicitHeight: 40
                            ToolTip.visible: hovered
                            ToolTip.text: qsTr("Settings")
                            Accessible.role: Accessible.Button
                            Accessible.name: qsTr("Open settings")
                            onClicked: settingsDialog.open()
                        }
                    }

                    // Inline error banner
                    Rectangle {
                        visible: player.errorMessage.length > 0
                        Layout.fillWidth: true
                        implicitHeight: errorRow.implicitHeight + 20
                        radius: 8
                        color: theme.errorBg
                        border.color: theme.errorBorder
                        border.width: 1

                        Accessible.role: Accessible.AlertMessage
                        Accessible.name: player.errorMessage

                        RowLayout {
                            id: errorRow
                            anchors.fill: parent
                            anchors.margins: 10
                            spacing: 12

                            Label {
                                Layout.fillWidth: true
                                text: player.errorMessage
                                color: theme.errorText
                                wrapMode: Text.Wrap
                            }

                            Button {
                                text: qsTr("Dismiss")
                                Accessible.role: Accessible.Button
                                Accessible.name: qsTr("Dismiss error message")
                                onClicked: player.clearError()
                            }
                        }
                    }

                    // Library View (Songs dense table / Albums grid / Artists list)
                    ColumnLayout {
                        visible: window.activeTab === 0
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        spacing: 10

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
                                    Accessible.role: Accessible.PageTab
                                    Accessible.name: qsTr("Library %1 view").arg(modelData)
                                    Accessible.checked: window.librarySubTab === index
                                    onClicked: window.librarySubTab = index
                                }
                            }

                            Item { Layout.fillWidth: true }

                            Rectangle {
                                visible: window.selectedArtistFilter.length > 0 || window.selectedAlbumFilter.length > 0
                                radius: 14
                                color: theme.accentSubtle
                                border.color: theme.borderAccent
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
                                        color: theme.textAccent
                                        font.pixelSize: 12
                                    }

                                    ToolButton {
                                        text: "×"
                                        implicitWidth: 24
                                        implicitHeight: 24
                                        Accessible.role: Accessible.Button
                                        Accessible.name: qsTr("Clear library filter")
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
                            color: theme.bgSurface
                            border.color: theme.borderSubtle
                            border.width: 1

                            ColumnLayout {
                                anchors.centerIn: parent
                                width: Math.min(parent.width - 48, 460)
                                spacing: 12

                                Label {
                                    Layout.alignment: Qt.AlignHCenter
                                    text: player.libraryScanning
                                          ? (player.libraryScanTotal > 0
                                             ? qsTr("Scanning your music library (%1 / %2 files)...")
                                                   .arg(player.libraryScanProcessed)
                                                   .arg(player.libraryScanTotal)
                                             : qsTr("Scanning your music library..."))
                                          : qsTr("Your local music library is empty")
                                    color: theme.textPrimary
                                    font.pixelSize: 18
                                    font.weight: Font.DemiBold
                                    horizontalAlignment: Text.AlignHCenter
                                    wrapMode: Text.Wrap
                                    Layout.fillWidth: true
                                }

                                Label {
                                    Layout.alignment: Qt.AlignHCenter
                                    text: qsTr("Add one or more music folders to recursively scan ID3/Vorbis/MP4 tags, cache album art thumbnails, and watch for new or edited tracks automatically — or drop a single file onto this window.")
                                    color: theme.textSecondary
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

                        // DENSE TRACK TABLE (desktop) / TOUCH LIST (mobile)
                        TrackTableView {
                            visible: player.libraryTrackCount > 0 && window.librarySubTab === 0
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            player: player
                            theme: theme
                            isCompact: window.isCompact
                            songsModel: window.songsModel
                            formatTimeFn: window.formatTime
                            onAddToPlaylistRequested: function(trackId, trackTitle) {
                                window.openAddTrackToPlaylistDialog(trackId, trackTitle)
                            }
                            onOpenArtistRequested: function(artist) {
                                window.selectedArtistFilter = artist
                                window.selectedAlbumFilter = ""
                                window.librarySubTab = 0
                                window.refreshLibraryModels()
                            }
                            onOpenAlbumRequested: function(album) {
                                window.selectedArtistFilter = ""
                                window.selectedAlbumFilter = album
                                window.librarySubTab = 0
                                window.refreshLibraryModels()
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

                            Accessible.role: Accessible.List
                            Accessible.name: qsTr("Albums grid, %1 albums").arg(window.albumsModel.length)

                            delegate: Item {
                                required property var modelData
                                width: GridView.view.cellWidth
                                height: GridView.view.cellHeight

                                Rectangle {
                                    anchors.fill: parent
                                    anchors.margins: 6
                                    radius: 10
                                    color: albumMouse.containsMouse ? theme.bgRowHover : theme.bgSurface
                                    border.color: theme.borderSubtle
                                    border.width: 1

                                    Accessible.role: Accessible.ListItem
                                    Accessible.name: qsTr("Album %1 by %2, %3 tracks")
                                        .arg(modelData.album)
                                        .arg(modelData.artist)
                                        .arg(modelData.trackCount)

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
                                            color: theme.bgArtwork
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
                                                color: theme.textMuted
                                                font.pixelSize: 36
                                                Accessible.ignored: true
                                            }
                                        }

                                        Label {
                                            Layout.fillWidth: true
                                            text: modelData.album
                                            color: theme.textPrimary
                                            font.pixelSize: 13
                                            font.weight: Font.DemiBold
                                            elide: Text.ElideRight
                                        }

                                        Label {
                                            Layout.fillWidth: true
                                            text: modelData.artist
                                            color: theme.textSecondary
                                            font.pixelSize: 12
                                            elide: Text.ElideRight
                                        }

                                        Label {
                                            Layout.fillWidth: true
                                            text: modelData.year
                                                  ? qsTr("%1 • %2 tracks").arg(modelData.year).arg(modelData.trackCount)
                                                  : qsTr("%1 tracks").arg(modelData.trackCount)
                                            color: theme.textMuted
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

                            Accessible.role: Accessible.List
                            Accessible.name: qsTr("Artists list, %1 artists").arg(window.artistsModel.length)

                            delegate: Rectangle {
                                required property var modelData
                                width: ListView.view.width
                                height: 60
                                radius: 8
                                color: artistMouse.containsMouse ? theme.bgRowHover : theme.bgSurface
                                border.color: theme.borderSubtle
                                border.width: 1

                                Accessible.role: Accessible.ListItem
                                Accessible.name: qsTr("Artist %1, %2 albums, %3 songs")
                                    .arg(modelData.artist)
                                    .arg(modelData.albumCount)
                                    .arg(modelData.trackCount)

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
                                        color: theme.bgArtwork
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
                                            color: theme.textAccent
                                            font.pixelSize: 16
                                            font.weight: Font.DemiBold
                                            Accessible.ignored: true
                                        }
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 2

                                        Label {
                                            Layout.fillWidth: true
                                            text: modelData.artist
                                            color: theme.textPrimary
                                            font.pixelSize: 14
                                            font.weight: Font.DemiBold
                                            elide: Text.ElideRight
                                        }

                                        Label {
                                            Layout.fillWidth: true
                                            text: qsTr("%1 albums • %2 songs")
                                                  .arg(modelData.albumCount)
                                                  .arg(modelData.trackCount)
                                            color: theme.textSecondary
                                            font.pixelSize: 12
                                        }
                                    }

                                    Label {
                                        text: window.formatTime(modelData.totalDurationSecs)
                                        color: theme.textSecondary
                                        font.pixelSize: 12
                                        font.family: "monospace"
                                    }
                                }
                            }
                        }
                    }

                    // Virtual Playlists Tab
                    PlaylistsView {
                        id: playlistsView
                        visible: window.activeTab === 1
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        player: player
                        theme: theme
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

                    // Instant Search Tab
                    SearchView {
                        id: searchView
                        visible: window.activeTab === 2
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        player: player
                        theme: theme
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

                    // Interactive 10-Band Equalizer & Real-Time DSP Tab
                    EqualizerView {
                        id: equalizerView
                        visible: window.activeTab === 3
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        player: player
                        theme: theme
                        isCompact: window.isCompact
                    }
                }
            }

            // Interactive Playback Queue side panel (desktop multi-pane right sidebar)
            QueuePanel {
                visible: window.showQueuePanel && !window.isCompact
                Layout.preferredWidth: 320
                Layout.fillHeight: true
                player: player
                theme: theme
                queueState: window.queueState
                formatTimeFn: window.formatTime
                onCloseRequested: window.showQueuePanel = false
                onAddToPlaylistRequested: function(trackId, trackTitle) {
                    window.openAddTrackToPlaylistDialog(trackId, trackTitle)
                }
            }
        }

        // DESKTOP NOW PLAYING BAR (with real-audio WaveformScrubber & click-to-expand artwork)
        Rectangle {
            visible: !window.isCompact
            Layout.fillWidth: true
            implicitHeight: nowPlayingCol.implicitHeight + 20
            color: theme.bgNowPlaying

            Accessible.role: Accessible.Pane
            Accessible.name: qsTr("Now Playing transport bar")

            Rectangle {
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                height: 1
                color: theme.borderSubtle
            }

            ColumnLayout {
                id: nowPlayingCol
                anchors.fill: parent
                anchors.leftMargin: 16
                anchors.rightMargin: 16
                anchors.topMargin: 10
                anchors.bottomMargin: 10
                spacing: 8

                // Waveform / progress scrubber row
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 10

                    Label {
                        text: window.formatTime(desktopWaveform.displaySecs)
                        color: theme.textPrimary
                        font.pixelSize: 12
                        font.family: "monospace"
                        Layout.preferredWidth: 48
                    }

                    WaveformScrubber {
                        id: desktopWaveform
                        Layout.fillWidth: true
                        Layout.preferredHeight: 34
                        theme: theme
                        peaks: window.waveformPeaks
                        positionSecs: player.positionSecs
                        durationSecs: player.durationSecs
                        interactive: player.hasTrack
                        loading: player.waveformLoading
                        formatTimeFn: window.formatTime
                        onSeekRequested: function(targetSecs) {
                            player.seekTo(targetSecs)
                        }
                    }

                    Label {
                        text: window.formatTime(player.durationSecs)
                        color: theme.textSecondary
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

                    // Current track album art thumbnail (click to expand full-screen Now Playing)
                    Rectangle {
                        Layout.preferredWidth: 44
                        Layout.preferredHeight: 44
                        radius: 6
                        color: theme.bgArtwork
                        border.color: artHover.containsMouse ? theme.borderAccent : theme.borderSubtle
                        border.width: 1
                        clip: true

                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("Open full-screen now playing view")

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
                            color: theme.textMuted
                            font.pixelSize: 20
                            Accessible.ignored: true
                        }

                        MouseArea {
                            id: artHover
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: window.showFullScreenPlayer = true
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2

                        Label {
                            text: player.currentTitle
                            color: theme.textPrimary
                            font.pixelSize: 14
                            font.weight: Font.Medium
                            elide: Text.ElideRight
                            Layout.fillWidth: true
                        }

                        Label {
                            text: player.hasTrack
                                  ? qsTr("%1 • %2").arg(player.currentArtist).arg(window.formatAudioSpec(player.currentFormat, player.sampleRate, player.channels))
                                  : player.currentArtist
                            color: theme.textSecondary
                            font.pixelSize: 12
                            elide: Text.ElideRight
                            Layout.fillWidth: true
                        }
                    }

                    // Playback speed selector
                    ComboBox {
                        Layout.preferredWidth: 84
                        model: ["0.5x", "0.75x", "1.0x", "1.25x", "1.5x", "2.0x"]
                        Accessible.role: Accessible.ComboBox
                        Accessible.name: qsTr("Playback speed")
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

                    // Volume controls
                    RowLayout {
                        spacing: 6

                        Button {
                            text: player.volume <= 0.001 ? qsTr("Muted") : qsTr("Vol")
                            Accessible.role: Accessible.Button
                            Accessible.name: player.volume <= 0.001 ? qsTr("Unmute audio") : qsTr("Mute audio")
                            onClicked: window.toggleMute()
                        }

                        Slider {
                            id: volumeSlider
                            Layout.preferredWidth: 96
                            from: 0.0
                            to: 1.0
                            value: 1.0
                            Accessible.role: Accessible.Slider
                            Accessible.name: qsTr("Volume, %1 percent").arg(Math.round(value * 100))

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
                        text: qsTr("Shuffle: %1").arg(player.shuffleMode)
                        highlighted: player.shuffleMode !== "Off"
                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("Cycle shuffle mode, currently %1").arg(player.shuffleMode)
                        onClicked: player.cycleShuffleMode()
                    }

                    Button {
                        text: qsTr("Repeat: %1").arg(player.repeatMode)
                        highlighted: player.repeatMode !== "Off"
                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("Cycle repeat mode, currently %1").arg(player.repeatMode)
                        onClicked: player.cycleRepeatMode()
                    }

                    Button {
                        text: player.queueCount > 0 ? qsTr("Queue (%1)").arg(player.queueCount) : qsTr("Queue")
                        highlighted: window.showQueuePanel
                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("Toggle playback queue panel, %1 tracks queued").arg(player.queueCount)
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
                        ToolTip.text: qsTr("Previous Track (Ctrl/Cmd+Left)")
                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("Previous track")
                        onClicked: player.previousTrack()
                    }

                    Button {
                        text: player.playing ? qsTr("Pause") : qsTr("Play")
                        highlighted: true
                        enabled: player.hasTrack
                        Accessible.role: Accessible.Button
                        Accessible.name: player.playing
                            ? qsTr("Pause %1").arg(player.currentTitle)
                            : qsTr("Play %1").arg(player.currentTitle)
                        onClicked: player.togglePlayback()
                    }

                    Button {
                        text: "⏭"
                        enabled: player.canGoNext
                        ToolTip.visible: hovered
                        ToolTip.text: qsTr("Next Track (Ctrl/Cmd+Right)")
                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("Next track")
                        onClicked: player.nextTrack()
                    }

                    Button {
                        text: qsTr("Stop")
                        enabled: player.hasTrack && player.playbackState !== "Stopped"
                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("Stop playback")
                        onClicked: player.stop()
                    }
                }
            }
        }

        // MOBILE SWIPE-TO-SKIP & PULL-UP MINI-PLAYER
        MobileMiniPlayer {
            visible: window.isCompact
            Layout.fillWidth: true
            player: player
            theme: theme
            onExpandRequested: window.showFullScreenPlayer = true
        }

        // MOBILE TOUCH-FRIENDLY BOTTOM NAVIGATION BAR
        Rectangle {
            visible: window.isCompact
            Layout.fillWidth: true
            Layout.preferredHeight: 62
            color: theme.bgBottomBar

            Accessible.role: Accessible.PageTabList
            Accessible.name: qsTr("Main navigation bar")

            Rectangle {
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                height: 1
                color: theme.borderSubtle
            }

            RowLayout {
                anchors.fill: parent
                spacing: 0

                Repeater {
                    model: window.navItems
                    delegate: Item {
                        required property int index
                        required property var modelData
                        readonly property bool selected: window.activeTab === index

                        Layout.fillWidth: true
                        Layout.fillHeight: true

                        Accessible.role: Accessible.PageTab
                        Accessible.name: modelData.label
                        Accessible.checked: selected

                        // Active top indicator bar
                        Rectangle {
                            visible: selected
                            anchors.top: parent.top
                            anchors.horizontalCenter: parent.horizontalCenter
                            width: Math.min(parent.width - 16, 48)
                            height: 3
                            radius: 1.5
                            color: theme.accentBright
                        }

                        ColumnLayout {
                            anchors.centerIn: parent
                            spacing: 2

                            Label {
                                Layout.alignment: Qt.AlignHCenter
                                text: modelData.icon
                                color: selected ? theme.accentBright : theme.textSecondary
                                font.pixelSize: 16
                                Accessible.ignored: true
                            }

                            Label {
                                Layout.alignment: Qt.AlignHCenter
                                text: modelData.shortLabel
                                color: selected ? theme.textPrimary : theme.textSecondary
                                font.pixelSize: 11
                                font.weight: selected ? Font.DemiBold : Font.Normal
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: window.activeTab = index
                        }
                    }
                }
            }
        }
    }

    // PULL-UP FULL-SCREEN NOW PLAYING PLAYER OVERLAY
    FullScreenPlayer {
        id: fullScreenPlayer
        anchors.left: parent.left
        anchors.right: parent.right
        height: parent.height
        open: window.showFullScreenPlayer
        player: player
        theme: theme
        waveformPeaks: window.waveformPeaks
        formatTimeFn: window.formatTime
        formatAudioSpecFn: window.formatAudioSpec
        cycleSpeedFn: window.cycleSpeed
        lastNonZeroVolume: window.lastNonZeroVolume
        onCloseRequested: window.showFullScreenPlayer = false
        onOpenQueueRequested: {
            window.showQueuePanel = true
            window.refreshQueueState()
        }
        onOpenEqualizerRequested: {
            window.activeTab = 3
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
            theme: theme
            queueState: window.queueState
            formatTimeFn: window.formatTime
            onCloseRequested: window.showQueuePanel = false
            onAddToPlaylistRequested: function(trackId, trackTitle) {
                window.openAddTrackToPlaylistDialog(trackId, trackTitle)
            }
        }
    }
}
