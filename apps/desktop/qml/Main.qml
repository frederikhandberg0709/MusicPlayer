import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Effects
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
    palette.highlight: theme.accentSettled
    palette.highlightedText: theme.textOnAccent
    palette.placeholderText: theme.textMuted
    palette.mid: theme.borderSubtle

    ThemePalette {
        id: theme
        mode: player.themeMode
        Component.onCompleted: accentSettle.apply()
    }

    // Every cover-colour change starts a 700 ms fade that re-tints all accent tokens each frame.
    // While the user skips quickly only the first change applies at once; the rest wait until
    // they settle on a track, so a burst of skips costs two fades instead of one per song.
    Timer {
        id: accentSettle
        interval: 450
        onTriggered: apply()
        function apply() {
            theme.artworkAccent = player.artworkAccent || ""
            theme.artworkAccentAlt = player.artworkAccentAlt || ""
        }
        function request() {
            // callLater: both accent properties change in the same update; apply them together.
            if (!running)
                Qt.callLater(apply)
            restart()
        }
    }
    Connections {
        target: player
        function onArtworkAccentChanged() { accentSettle.request() }
        function onArtworkAccentAltChanged() { accentSettle.request() }
    }
    // Use inside delegates: there `theme: theme` would bind a component's own `theme` property to itself.
    readonly property var themeRef: theme

    readonly property bool isCompact: width < 720
    // The queue docks as a right sidebar only when the content beside it keeps a usable
    // width (sidebar 264 + queue 320 + ~720 content); narrower windows get an overlay.
    readonly property bool queueDocked: width >= 1320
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
    property string pendingAddTrackArtist: ""
    property string pendingAddTrackArtworkUrl: ""

    readonly property var speedOptions: [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
    readonly property var navItems: [
        { label: qsTr("Library"), shortLabel: qsTr("Library"), icon: "library" },
        { label: qsTr("Playlists"), shortLabel: qsTr("Playlists"), icon: "playlists" },
        { label: qsTr("Search"), shortLabel: qsTr("Search"), icon: "search" },
        { label: qsTr("Settings"), shortLabel: qsTr("Settings"), icon: "settings" }
    ]
    readonly property int settingsTab: 3

    // Nav-bar / sidebar tap. Tapping the current tab again pops its sub-screen
    // (Settings → Equalizer, Playlists → playlist).
    function selectTab(index) {
        window.showFullScreenPlayer = false
        if (index === window.settingsTab && window.activeTab === window.settingsTab)
            settingsView.page = ""
        if (index === 1 && window.activeTab === 1)
            playlistsView.showList()
        window.activeTab = index
    }
    function openSettings() {
        window.showFullScreenPlayer = false
        settingsView.page = ""
        window.activeTab = window.settingsTab
    }
    function openEqualizer() {
        window.showFullScreenPlayer = false
        settingsView.page = "equalizer"
        window.activeTab = window.settingsTab
    }
    function openFolderPicker() {
        folderDialog.open()
    }
    function openAudioFilePicker() {
        fileDialog.open()
    }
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
        pendingAddTrackArtist = ""
        pendingAddTrackArtworkUrl = ""
        for (var i = 0; i < songsModel.length; i++) {
            if (songsModel[i].id === trackId) {
                pendingAddTrackArtist = songsModel[i].artist || ""
                pendingAddTrackArtworkUrl = songsModel[i].artworkUrl || ""
                break
            }
        }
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
                playlistsView.openPlaylist(newId)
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
                        onTriggered: window.openSettings()
                    }

                    Platform.MenuItem {
                        text: qsTr("Open Audio File...")
                        shortcut: StandardKey.Open
                        onTriggered: window.openAudioFilePicker()
                    }

                    Platform.MenuItem {
                        text: qsTr("Add Music Folder...")
                        shortcut: "Ctrl+Shift+O"
                        onTriggered: window.openFolderPicker()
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
                        text: qsTr("Settings")
                        shortcut: "Ctrl+4"
                        checkable: true
                        checked: window.activeTab === window.settingsTab && settingsView.page === ""
                        onTriggered: window.openSettings()
                    }

                    Platform.MenuItem {
                        text: qsTr("Equalizer")
                        checkable: true
                        checked: window.activeTab === window.settingsTab && settingsView.page === "equalizer"
                        onTriggered: window.openEqualizer()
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
                onTriggered: window.openAudioFilePicker()
            }

            MenuItem {
                text: qsTr("Add Music Folder...")
                onTriggered: window.openFolderPicker()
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
                onTriggered: window.openSettings()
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

    // Reusable sheet to add any Library, Search or Queue song to a virtual playlist
    AddToPlaylistDialog {
        id: addToPlaylistDialog
        theme: theme
        player: player
        playlists: window.playlistsModel
        backdropItem: window.background
        contentSourceItem: window.contentItem
        trackId: window.pendingAddTrackId
        trackTitle: window.pendingAddTrackTitle
        trackArtist: window.pendingAddTrackArtist
        artworkUrl: window.pendingAddTrackArtworkUrl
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
        onActivated: window.openSettings()
    }
    Shortcut {
        sequences: [StandardKey.Open]
        enabled: !window.useNativeMenuBar
        onActivated: window.openAudioFilePicker()
    }
    Shortcut {
        sequence: "Ctrl+Shift+O"
        enabled: !window.useNativeMenuBar
        onActivated: window.openFolderPicker()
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
        onActivated: window.openSettings()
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

    // Blurred-artwork ambient glow behind the whole window (see docs/DESIGN.md)
    background: AmbientBackdrop {
        theme: theme
        artworkUrl: player.currentArtworkUrl || ""
        playing: player.playing
        strength: player.blurStrength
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

            // Desktop persistent multi-pane sidebar (glass over the ambient backdrop)
            Rectangle {
                visible: !window.isCompact
                Layout.preferredWidth: 264
                Layout.fillHeight: true
                color: theme.bgGlassSidebar

                Accessible.role: Accessible.Pane
                Accessible.name: qsTr("Navigation sidebar")

                Rectangle {
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    anchors.right: parent.right
                    width: 1
                    color: theme.borderGlass
                }

                ColumnLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 18
                    anchors.rightMargin: 18
                    anchors.topMargin: 20
                    anchors.bottomMargin: 20
                    spacing: 4

                    // Wordmark
                    RowLayout {
                        Layout.bottomMargin: 18
                        Layout.leftMargin: 4
                        spacing: 10

                        Rectangle {
                            Layout.preferredWidth: 28
                            Layout.preferredHeight: 28
                            radius: 9
                            gradient: Gradient {
                                orientation: Gradient.Horizontal
                                GradientStop { position: 0.0; color: theme.accent }
                                GradientStop { position: 1.0; color: theme.accentAlt }
                            }
                            layer.enabled: true
                            layer.effect: MultiEffect {
                                shadowEnabled: true
                                shadowColor: theme.accentGlow
                                shadowBlur: 0.8
                                blurMax: 20
                                shadowOpacity: 0.7
                                autoPaddingEnabled: true
                            }

                            Glyph {
                                anchors.centerIn: parent
                                width: 15
                                height: 15
                                name: "music"
                                color: theme.textOnAccent
                                strokeWidth: 2.4
                            }
                        }

                        Label {
                            text: qsTr("MusicPlayer")
                            color: theme.textPrimary
                            font.pixelSize: 18
                            font.weight: Font.Bold
                            font.letterSpacing: -0.3
                        }
                    }

                    Repeater {
                        model: window.navItems
                        delegate: SidebarNavItem {
                            required property int index
                            required property var modelData
                            Layout.fillWidth: true
                            theme: window.themeRef
                            icon: modelData.icon
                            label: modelData.label
                            selected: window.activeTab === index
                            onClicked: window.selectTab(index)
                        }
                    }

                    Item { Layout.fillHeight: true; Layout.minimumHeight: 16 }

                    // Big artwork + labels for the current track
                    NowPlayingCard {
                        Layout.fillWidth: true
                        player: player
                        theme: theme
                        glowStrength: player.glowStrength
                        glowHoverStrength: player.glowHoverStrength
                        onExpandRequested: window.showFullScreenPlayer = true
                    }

                    // Quiet status chips
                    Flow {
                        Layout.fillWidth: true
                        Layout.topMargin: 14
                        spacing: 6

                        Rectangle {
                            visible: player.libraryScanning
                            width: scanLbl.implicitWidth + 16
                            height: 22
                            radius: 11
                            color: theme.navSelected

                            Label {
                                id: scanLbl
                                anchors.centerIn: parent
                                text: player.libraryScanTotal > 0
                                      ? qsTr("Scanning %1 / %2").arg(player.libraryScanProcessed).arg(player.libraryScanTotal)
                                      : qsTr("Scanning library…")
                                color: theme.accentBright
                                font.pixelSize: 11
                                font.weight: Font.Medium
                            }
                        }

                        Rectangle {
                            width: eqLbl.implicitWidth + 16
                            height: 22
                            radius: 11
                            color: eqChipMouse.containsMouse ? theme.bgHover : theme.bgChip
                            border.color: theme.borderGlass
                            border.width: 1

                            Accessible.role: Accessible.Button
                            Accessible.name: qsTr("Open equalizer, %1").arg(eqLbl.text)

                            Label {
                                id: eqLbl
                                anchors.centerIn: parent
                                text: player.eqBypassed
                                      ? qsTr("EQ off")
                                      : (player.eqModified
                                         ? qsTr("EQ · %1*").arg(player.activeEqPreset)
                                         : qsTr("EQ · %1").arg(player.activeEqPreset))
                                color: player.eqBypassed ? theme.textMuted : theme.textSecondary
                                font.pixelSize: 11
                                font.weight: Font.Medium
                            }

                            MouseArea {
                                id: eqChipMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: window.openEqualizer()
                            }
                        }
                    }
                }
            }

            // Main content area (transparent so the ambient backdrop shows through)
            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true

                ColumnLayout {
                    anchors.fill: parent
                    anchors.leftMargin: window.isCompact ? 12 : 32
                    anchors.rightMargin: window.isCompact ? 12 : 28
                    anchors.topMargin: window.isCompact ? 12 : 26
                    // No bottom margin: lists scroll right up to the transport bar's top border
                    spacing: 14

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

                            SegmentedTabs {
                                theme: theme
                                model: [qsTr("Songs"), qsTr("Albums"), qsTr("Artists")]
                                currentIndex: window.librarySubTab
                                accessibleContext: qsTr("Library")
                                onActivated: function(index) { window.librarySubTab = index }
                            }

                            Item { Layout.fillWidth: true }

                            // Scan progress (only while scanning). Library counts live in
                            // Settings → Library & Files.
                            Label {
                                visible: player.libraryScanning
                                Layout.minimumWidth: 0
                                Layout.rightMargin: 4
                                elide: Text.ElideRight
                                text: player.libraryScanTotal > 0
                                      ? qsTr("Scanning %1 / %2").arg(player.libraryScanProcessed).arg(player.libraryScanTotal)
                                      : qsTr("Scanning…")
                                color: theme.accentBright
                                font.pixelSize: 12
                                font.weight: Font.Medium
                                font.features: { "tnum": 1 }
                            }

                            Rectangle {
                                visible: window.selectedArtistFilter.length > 0 || window.selectedAlbumFilter.length > 0
                                radius: height / 2
                                color: theme.navSelected
                                border.color: theme.borderGlass
                                implicitWidth: filterRow.implicitWidth + 20
                                implicitHeight: 32
                                Layout.maximumWidth: 360

                                RowLayout {
                                    id: filterRow
                                    anchors.verticalCenter: parent.verticalCenter
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.leftMargin: 14
                                    anchors.rightMargin: 4
                                    spacing: 6

                                    Label {
                                        Layout.fillWidth: true
                                        text: window.selectedAlbumFilter.length > 0
                                              ? qsTr("Album · %1").arg(window.selectedAlbumFilter)
                                              : qsTr("Artist · %1").arg(window.selectedArtistFilter)
                                        color: theme.textAccent
                                        font.pixelSize: 12
                                        font.weight: Font.Medium
                                        elide: Text.ElideRight
                                    }

                                    IconButton {
                                        theme: theme
                                        size: 24
                                        iconSize: 12
                                        icon: "close"
                                        tooltip: qsTr("Clear library filter")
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
                            // A card, not a scroller: keep it off the transport bar
                            Layout.bottomMargin: window.isCompact ? 8 : 12
                            radius: theme.radiusLg
                            color: theme.bgChip
                            border.color: theme.borderGlass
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

                                    IconButton {
                                        theme: theme
                                        primary: true
                                        size: 40
                                        iconSize: 16
                                        icon: "plus"
                                        text: qsTr("Add Music Folder…")
                                        onClicked: window.openFolderPicker()
                                    }

                                    IconButton {
                                        theme: theme
                                        size: 40
                                        text: qsTr("Open Single File…")
                                        onClicked: window.openAudioFilePicker()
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
                            id: albumsGrid
                            visible: player.libraryTrackCount > 0 && window.librarySubTab === 1
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            clip: true
                            // Breathing room under the last item, which scrolls up to the transport bar
                            bottomMargin: 16
                            cellWidth: window.isCompact ? Math.floor(width / 2) : Math.floor(width / Math.max(1, Math.floor(width / 196)))
                            cellHeight: cellWidth + 64
                            model: window.albumsModel
                            cacheBuffer: 960
                            boundsBehavior: Flickable.StopAtBounds
                            rebound: Transition { NumberAnimation { properties: "x,y"; duration: 420; easing.type: Easing.OutQuint } }
                            Component.onCompleted: ScrollPhysics.installOverscrollFilter(albumsGrid)
                            ScrollBar.vertical: OverlayScrollBar {
                                policy: albumsGrid.contentHeight + albumsGrid.topMargin + albumsGrid.bottomMargin > albumsGrid.height + 0.5
                                    ? ScrollBar.AsNeeded
                                    : ScrollBar.AlwaysOff
                            }

                            Accessible.role: Accessible.List
                            Accessible.name: qsTr("Albums grid, %1 albums").arg(window.albumsModel.length)

                            delegate: Item {
                                id: albumCell
                                required property var modelData
                                width: GridView.view.cellWidth
                                height: GridView.view.cellHeight

                                Accessible.role: Accessible.ListItem
                                Accessible.name: qsTr("Album %1 by %2, %3 tracks")
                                    .arg(modelData.album)
                                    .arg(modelData.artist)
                                    .arg(modelData.trackCount)

                                Rectangle {
                                    anchors.fill: parent
                                    anchors.margins: 4
                                    radius: theme.radiusLg
                                    color: albumMouse.containsMouse ? theme.bgHover : "transparent"
                                    Behavior on color { ColorAnimation { duration: 140 } }
                                }

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 12
                                    spacing: 3

                                    ArtworkImage {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: width
                                        Layout.bottomMargin: 7
                                        theme: window.themeRef
                                        source: albumCell.modelData.artworkUrl || ""
                                        radius: window.themeRef.radiusMd + 2
                                        sourceSize: 320
                                        scale: albumMouse.pressed ? 0.97 : (albumMouse.containsMouse ? 1.03 : 1.0)
                                        Behavior on scale { NumberAnimation { duration: 200; easing.type: Easing.OutBack } }
                                    }

                                    Label {
                                        Layout.fillWidth: true
                                        text: albumCell.modelData.album
                                        color: theme.textPrimary
                                        font.pixelSize: 13
                                        font.weight: Font.DemiBold
                                        elide: Text.ElideRight
                                    }

                                    Label {
                                        Layout.fillWidth: true
                                        text: albumCell.modelData.year
                                              ? qsTr("%1 · %2").arg(albumCell.modelData.artist).arg(albumCell.modelData.year)
                                              : albumCell.modelData.artist
                                        color: theme.textSecondary
                                        font.pixelSize: 12
                                        elide: Text.ElideRight
                                    }

                                    Item { Layout.fillHeight: true }
                                }

                                MouseArea {
                                    id: albumMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        window.selectedAlbumFilter = albumCell.modelData.album
                                        window.librarySubTab = 0
                                        window.refreshLibraryModels()
                                    }
                                }
                            }
                        }

                        // ARTISTS GRID VIEW
                        GridView {
                            id: artistsGrid
                            visible: player.libraryTrackCount > 0 && window.librarySubTab === 2
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            clip: true
                            // Breathing room under the last item, which scrolls up to the transport bar
                            bottomMargin: 16
                            cellWidth: window.isCompact ? Math.floor(width / 2) : Math.floor(width / Math.max(1, Math.floor(width / 196)))
                            cellHeight: cellWidth + 64
                            model: window.artistsModel
                            cacheBuffer: 960
                            boundsBehavior: Flickable.StopAtBounds
                            rebound: Transition { NumberAnimation { properties: "x,y"; duration: 420; easing.type: Easing.OutQuint } }
                            Component.onCompleted: ScrollPhysics.installOverscrollFilter(artistsGrid)
                            ScrollBar.vertical: OverlayScrollBar {
                                policy: artistsGrid.contentHeight + artistsGrid.topMargin + artistsGrid.bottomMargin > artistsGrid.height + 0.5
                                    ? ScrollBar.AsNeeded
                                    : ScrollBar.AlwaysOff
                            }

                            Accessible.role: Accessible.List
                            Accessible.name: qsTr("Artists grid, %1 artists").arg(window.artistsModel.length)

                            delegate: Item {
                                id: artistCell
                                required property var modelData
                                width: GridView.view.cellWidth
                                height: GridView.view.cellHeight

                                Accessible.role: Accessible.ListItem
                                Accessible.name: qsTr("Artist %1, %2 albums, %3 songs")
                                    .arg(modelData.artist)
                                    .arg(modelData.albumCount)
                                    .arg(modelData.trackCount)

                                Rectangle {
                                    anchors.fill: parent
                                    anchors.margins: 4
                                    radius: theme.radiusLg
                                    color: artistMouse.containsMouse ? theme.bgHover : "transparent"
                                    Behavior on color { ColorAnimation { duration: 140 } }
                                }

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 12
                                    spacing: 3

                                    ArtworkImage {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: width
                                        Layout.bottomMargin: 7
                                        theme: window.themeRef
                                        source: artistCell.modelData.artworkUrl || ""
                                        radius: width / 2
                                        sourceSize: 320
                                        scale: artistMouse.pressed ? 0.97 : (artistMouse.containsMouse ? 1.03 : 1.0)
                                        Behavior on scale { NumberAnimation { duration: 200; easing.type: Easing.OutBack } }
                                    }

                                    Label {
                                        Layout.fillWidth: true
                                        text: artistCell.modelData.artist
                                        color: theme.textPrimary
                                        font.pixelSize: 13
                                        font.weight: Font.DemiBold
                                        horizontalAlignment: Text.AlignHCenter
                                        elide: Text.ElideRight
                                    }

                                    Label {
                                        Layout.fillWidth: true
                                        text: qsTr("%1 albums · %2 songs")
                                              .arg(artistCell.modelData.albumCount)
                                              .arg(artistCell.modelData.trackCount)
                                        color: theme.textSecondary
                                        font.pixelSize: 12
                                        horizontalAlignment: Text.AlignHCenter
                                        elide: Text.ElideRight
                                    }

                                    Item { Layout.fillHeight: true }
                                }

                                MouseArea {
                                    id: artistMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        window.selectedArtistFilter = artistCell.modelData.artist
                                        window.selectedAlbumFilter = ""
                                        window.librarySubTab = 0
                                        window.refreshLibraryModels()
                                    }
                                }
                            }
                        }
                    }

                    // Virtual Playlists Tab
                    PlaylistsView {
                        id: playlistsView
                        visible: window.activeTab === 1
                        sheetBackdropItem: window.background
                        sheetContentItem: window.contentItem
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
                            playlistsView.openPlaylist(playlistId)
                        }
                        onRequestAddTrackToPlaylist: function(trackId, trackTitle) {
                            window.openAddTrackToPlaylistDialog(trackId, trackTitle)
                        }
                    }

                    // Settings Tab (includes the Equalizer sub-page)
                    SettingsView {
                        id: settingsView
                        visible: window.activeTab === window.settingsTab
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        player: player
                        theme: theme
                        isCompact: window.isCompact
                        foldersModel: window.foldersModel
                        themeOptions: window.themeOptions
                        onRequestAddFolder: window.openFolderPicker()
                        onRequestOpenFile: window.openAudioFilePicker()
                        onRequestOpenShortcuts: shortcutsDialog.open()
                    }
                }
            }

            // Interactive Playback Queue side panel (desktop multi-pane right sidebar)
            QueuePanel {
                visible: window.showQueuePanel && window.queueDocked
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

        // DESKTOP NOW PLAYING BAR (glass): waveform scrubber on top, transport centered below
        Rectangle {
            visible: !window.isCompact
            Layout.fillWidth: true
            implicitHeight: nowPlayingCol.implicitHeight + 24
            color: theme.bgGlassBar

            Accessible.role: Accessible.Pane
            Accessible.name: qsTr("Now Playing transport bar")

            Rectangle {
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                height: 1
                color: theme.borderGlass
            }

            ColumnLayout {
                id: nowPlayingCol
                anchors.fill: parent
                anchors.leftMargin: 22
                anchors.rightMargin: 22
                anchors.topMargin: 12
                anchors.bottomMargin: 12
                spacing: 8

                // Waveform / progress scrubber row
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 12

                    Label {
                        text: window.formatTime(desktopWaveform.displaySecs)
                        color: theme.textSecondary
                        font.pixelSize: 11
                        font.weight: Font.Medium
                        font.features: { "tnum": 1 }
                        Layout.preferredWidth: 40
                    }

                    WaveformScrubber {
                        id: desktopWaveform
                        Layout.fillWidth: true
                        Layout.preferredHeight: 32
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
                        color: theme.textMuted
                        font.pixelSize: 11
                        font.weight: Font.Medium
                        font.features: { "tnum": 1 }
                        horizontalAlignment: Text.AlignRight
                        Layout.preferredWidth: 40
                    }
                }

                // Transport & audio controls row: [format · speed] [transport] [queue · stop · volume]
                Item {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 50

                    RowLayout {
                        anchors.left: parent.left
                        anchors.right: transportRow.left
                        anchors.rightMargin: 16
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 8

                        Rectangle {
                            visible: player.hasTrack
                            Layout.maximumWidth: 220
                            implicitWidth: specLbl.implicitWidth + 18
                            implicitHeight: 24
                            radius: 12
                            color: theme.bgChip
                            border.color: theme.borderGlass

                            Label {
                                id: specLbl
                                anchors.fill: parent
                                anchors.leftMargin: 9
                                anchors.rightMargin: 9
                                verticalAlignment: Text.AlignVCenter
                                text: window.formatAudioSpec(player.currentFormat, player.sampleRate, player.channels)
                                color: theme.textSecondary
                                font.pixelSize: 11
                                font.weight: Font.Medium
                                elide: Text.ElideRight
                            }
                        }

                        IconButton {
                            id: speedButton
                            theme: theme
                            size: 28
                            text: (Math.abs(player.playbackSpeed - Math.round(player.playbackSpeed)) < 0.001
                                   ? player.playbackSpeed.toFixed(1)
                                   : ("" + player.playbackSpeed)) + "×"
                            active: Math.abs(player.playbackSpeed - 1.0) > 0.01
                            tooltip: qsTr("Playback speed")
                            onClicked: speedMenu.popup(speedButton, 0, -210)

                            ActionMenu {
                                id: speedMenu
                                theme: theme
                                headerTitle: qsTr("Playback Speed")
                                items: (window.speedOptions || []).map(function(opt) {
                                    return {
                                        text: opt + "×",
                                        checkable: true,
                                        checked: Math.abs(opt - player.playbackSpeed) < 0.02,
                                        triggered: function() { player.applyPlaybackSpeed(opt) }
                                    }
                                })
                            }
                        }

                        Item { Layout.fillWidth: true }
                    }

                    Row {
                        id: transportRow
                        anchors.centerIn: parent
                        spacing: 10

                        IconButton {
                            anchors.verticalCenter: parent.verticalCenter
                            theme: theme
                            icon: "shuffle"
                            active: player.shuffleMode !== "Off"
                            tooltip: qsTr("Shuffle: %1").arg(player.shuffleMode)
                            tooltipShortcut: "S"
                            onClicked: player.cycleShuffleMode()
                        }

                        IconButton {
                            anchors.verticalCenter: parent.verticalCenter
                            theme: theme
                            size: 38
                            iconSize: 18
                            icon: "previous"
                            enabled: player.canGoPrevious || player.hasTrack
                            tooltip: qsTr("Previous track")
                            tooltipShortcut: "Ctrl+Left"
                            onClicked: player.previousTrack()
                        }

                        IconButton {
                            anchors.verticalCenter: parent.verticalCenter
                            theme: theme
                            primary: true
                            size: 48
                            iconSize: 20
                            icon: player.playing ? "pause" : "play"
                            enabled: player.hasTrack
                            tooltip: player.playing ? qsTr("Pause") : qsTr("Play")
                            tooltipShortcut: "Space"
                            onClicked: player.togglePlayback()
                        }

                        IconButton {
                            anchors.verticalCenter: parent.verticalCenter
                            theme: theme
                            size: 38
                            iconSize: 18
                            icon: "next"
                            enabled: player.canGoNext
                            tooltip: qsTr("Next track")
                            tooltipShortcut: "Ctrl+Right"
                            onClicked: player.nextTrack()
                        }

                        IconButton {
                            anchors.verticalCenter: parent.verticalCenter
                            theme: theme
                            icon: player.repeatMode === "One" ? "repeat-one" : "repeat"
                            active: player.repeatMode !== "Off"
                            tooltip: qsTr("Repeat: %1").arg(player.repeatMode)
                            tooltipShortcut: "R"
                            onClicked: player.cycleRepeatMode()
                        }
                    }

                    Row {
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 6

                        IconButton {
                            anchors.verticalCenter: parent.verticalCenter
                            theme: theme
                            icon: "queue"
                            text: player.queueCount > 0 ? "" + player.queueCount : ""
                            active: window.showQueuePanel
                            tooltip: qsTr("Playback queue, %1 tracks queued").arg(player.queueCount)
                            tooltipShortcut: "Q"
                            onClicked: {
                                window.showQueuePanel = !window.showQueuePanel
                                if (window.showQueuePanel) {
                                    window.refreshQueueState()
                                }
                            }
                        }

                        VolumeControl {
                            anchors.verticalCenter: parent.verticalCenter
                            theme: theme
                            volume: player.volume
                            onMuteToggled: window.toggleMute()
                            onVolumeMoved: function(value) {
                                if (value > 0.001) {
                                    window.lastNonZeroVolume = value
                                }
                                player.applyVolume(value)
                            }
                        }
                    }
                }
            }
        }

        // MOBILE SWIPE-TO-SKIP & PULL-UP MINI-PLAYER
        MobileMiniPlayer {
            id: mobileMiniPlayer
            visible: window.isCompact
            Layout.fillWidth: true
            player: player
            theme: theme
            queueState: window.queueState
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

                        ColumnLayout {
                            anchors.centerIn: parent
                            spacing: 2

                            Glyph {
                                Layout.alignment: Qt.AlignHCenter
                                Layout.preferredWidth: 20
                                Layout.preferredHeight: 20
                                name: modelData.icon
                                color: selected ? theme.accentBright : theme.textSecondary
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
                            onClicked: window.selectTab(index)
                        }
                    }
                }
            }

            // Active top indicator bar. It lives on the bar rather than in each tab so it
            // can slide between tabs. Animating the tab position (not x) keeps it pinned
            // to its tab while the window resizes.
            Rectangle {
                id: mobileTabIndicator
                readonly property real slotWidth: parent.width / Math.max(1, window.navItems.length)
                property real position: window.activeTab
                Behavior on position { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }

                anchors.top: parent.top
                x: position * slotWidth + (slotWidth - width) / 2
                width: Math.min(slotWidth - 16, 48)
                height: 3
                radius: 1.5
                color: theme.accentBright
            }
        }
    }

    // PULL-UP FULL-SCREEN NOW PLAYING PLAYER OVERLAY
    // While a scroll gesture belongs to the full-screen player (a swipe down to dismiss moves
    // the player out from under the pointer), every scroll event goes to the player instead of
    // the view underneath. Wheel only: clicks and hovers pass through.
    MouseArea {
        anchors.fill: parent
        z: 60
        enabled: fullScreenPlayer.capturingWheel
        visible: enabled
        acceptedButtons: Qt.NoButton
        onWheel: function(wheel) { fullScreenPlayer.routeWheel(wheel) }
    }

    // Dims the page as the full-screen player slides over it (and brightens it as the player is
    // swiped away), so the player reads as a layer above the app rather than a flat cut.
    Rectangle {
        anchors.fill: parent
        z: 49
        color: theme.modalScrim
        opacity: fullScreenPlayer.coverage
        // Nothing to dim while the player covers the whole window.
        visible: opacity > 0.002 && fullScreenPlayer.y > 0.5
    }

    FullScreenPlayer {
        id: fullScreenPlayer
        anchors.left: parent.left
        anchors.right: parent.right
        height: parent.height
        open: window.showFullScreenPlayer
        pullUpDistance: mobileMiniPlayer.visible ? mobileMiniPlayer.pullUpDistance : 0
        pullUpVelocity: mobileMiniPlayer.visible ? mobileMiniPlayer.pullUpVelocity : 0
        player: player
        theme: theme
        queueState: window.queueState
        waveformPeaks: window.waveformPeaks
        formatTimeFn: window.formatTime
        formatAudioSpecFn: window.formatAudioSpec
        speedOptions: window.speedOptions
        blurStrength: player.blurStrength
        glowStrength: player.glowStrength
        onCloseRequested: window.showFullScreenPlayer = false
        onMuteToggled: window.toggleMute()
        onVolumeMoved: function(value) {
            if (value > 0.001) {
                window.lastNonZeroVolume = value
            }
            player.applyVolume(value)
        }
        onOpenQueueRequested: {
            window.showQueuePanel = true
            window.refreshQueueState()
        }
        onOpenEqualizerRequested: window.openEqualizer()
    }

    // Overlay drawer for the Playback Queue on windows too slim to dock it
    Drawer {
        id: compactQueueDrawer
        edge: Qt.RightEdge
        width: Math.min(window.width * 0.9, 340)
        height: window.height
        visible: !window.queueDocked && window.showQueuePanel
        // Edge swipes open it on touch screens only; on desktop the edge belongs to the scroll bars
        dragMargin: window.isCompact ? Qt.styleHints.startDragDistance : 0
        onClosed: {
            if (!window.queueDocked) {
                window.showQueuePanel = false
            }
        }

        // Dim the page beside the drawer so the overlay reads as a separate layer
        Overlay.modal: Rectangle {
            color: theme.modalScrim
        }

        // Frosted glass: a blurred copy of the page right under the drawer, tinted so
        // the content behind shows through only faintly.
        background: Item {
            id: queueDrawerGlass

            RectangularShadow {
                anchors.fill: parent
                blur: 40
                offset.x: -6
                color: theme.modalShadow
            }

            Item {
                anchors.fill: parent
                clip: true

                Item {
                    id: queueDrawerSnapshot
                    anchors.fill: parent
                    visible: false

                    Rectangle {
                        anchors.fill: parent
                        color: theme.bgWindow
                    }
                    // Window background (ambient artwork backdrop), cropped to the drawer
                    ShaderEffectSource {
                        anchors.fill: parent
                        sourceItem: compactQueueDrawer.visible ? window.background : null
                        live: compactQueueDrawer.visible
                        sourceRect: Qt.rect(compactQueueDrawer.x, compactQueueDrawer.y,
                                            queueDrawerGlass.width, queueDrawerGlass.height)
                        // Half resolution: the blur hides the detail and this keeps it cheap.
                        textureSize: Qt.size(Math.max(1, width / 2), Math.max(1, height / 2))
                    }
                    // Page content, cropped to the drawer
                    ShaderEffectSource {
                        anchors.fill: parent
                        sourceItem: compactQueueDrawer.visible ? window.contentItem : null
                        live: compactQueueDrawer.visible
                        sourceRect: Qt.rect(compactQueueDrawer.x - window.contentItem.x,
                                            compactQueueDrawer.y - window.contentItem.y,
                                            queueDrawerGlass.width, queueDrawerGlass.height)
                        textureSize: Qt.size(Math.max(1, width / 2), Math.max(1, height / 2))
                    }
                }

                MultiEffect {
                    anchors.fill: parent
                    source: queueDrawerSnapshot
                    autoPaddingEnabled: false
                    blurEnabled: true
                    blur: 1.0
                    blurMax: 48
                    blurMultiplier: 0.8
                    saturation: 0.15
                }

                Rectangle {
                    anchors.fill: parent
                    color: theme.bgGlassSidebar
                }
            }
        }

        QueuePanel {
            anchors.fill: parent
            // The drawer's frosted background shows through
            color: "transparent"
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
