import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Music.Player

Item {
    id: root

    required property var player
    required property var theme
    required property bool isCompact
    required property var formatTimeFn

    property bool losslessOnly: false
    property int durationPreset: 0 // 0 = Any, 1 = Short (<3m), 2 = Medium (3-6m), 3 = Long (>6m)
    property int categoryTab: 0    // 0 = All, 1 = Songs, 2 = Playlists, 3 = Artists, 4 = Albums

    property real elapsedMs: 0.0
    property int totalSongsCount: 0
    property var resultSongs: []
    property var resultPlaylists: []
    property var resultArtists: []
    property var resultAlbums: []

    signal openArtist(string artist)
    signal openAlbum(string album)
    signal openPlaylist(string playlistId)
    signal requestAddTrackToPlaylist(string trackId, string trackTitle)

    function focusInput() {
        searchField.forceActiveFocus()
        searchField.selectAll()
    }

    function minDurationForPreset() {
        if (durationPreset === 2) return 180
        if (durationPreset === 3) return 361
        return -1
    }

    function maxDurationForPreset() {
        if (durationPreset === 1) return 179
        if (durationPreset === 2) return 360
        return -1
    }

    function refreshSearch() {
        try {
            var raw = player.searchLibraryJson(
                searchField.text,
                losslessOnly,
                minDurationForPreset(),
                maxDurationForPreset()
            )
            var parsed = JSON.parse(raw)
            elapsedMs = parsed.elapsedMs || 0.0
            totalSongsCount = parsed.totalSongs || 0
            resultSongs = parsed.songs || []
            resultPlaylists = parsed.playlists || []
            resultArtists = parsed.artists || []
            resultAlbums = parsed.albums || []
        } catch (err) {
            elapsedMs = 0.0
            totalSongsCount = 0
            resultSongs = []
            resultPlaylists = []
            resultArtists = []
            resultAlbums = []
        }
    }

    function playSearchSongAt(idx) {
        var ids = []
        for (var i = 0; i < resultSongs.length; i++) {
            ids.push(resultSongs[i].id)
        }
        player.playTrackList(JSON.stringify(ids), idx)
    }

    function openSongContextMenu(idx, track, sourceItem, x, y) {
        if (!track)
            return
        songContextMenu.contextIndex = idx
        songContextMenu.contextTrack = track
        if (sourceItem !== undefined && sourceItem !== null) {
            songContextMenu.popup(sourceItem, x, y)
        } else {
            songContextMenu.popup()
        }
    }

    ActionMenu {
        id: songContextMenu
        theme: root.theme
        property int contextIndex: -1
        property var contextTrack: null
        headerTitle: contextTrack ? (contextTrack.title || "") : ""
        headerSubtitle: contextTrack ? (contextTrack.artist || "") : ""
        headerArtworkUrl: contextTrack ? (contextTrack.artworkUrl || "") : ""
        items: [
            {
                text: qsTr("Play"),
                enabled: songContextMenu.contextIndex >= 0,
                triggered: function() { root.playSearchSongAt(songContextMenu.contextIndex) }
            },
            { separator: true },
            {
                text: qsTr("Play Next"),
                enabled: songContextMenu.contextTrack !== null,
                triggered: function() {
                    if (songContextMenu.contextTrack)
                        player.playNext(songContextMenu.contextTrack.id)
                }
            },
            {
                text: qsTr("Add to Up Next Queue"),
                enabled: songContextMenu.contextTrack !== null,
                triggered: function() {
                    if (songContextMenu.contextTrack)
                        player.addToQueue(songContextMenu.contextTrack.id)
                }
            },
            {
                text: qsTr("Add to Playlist..."),
                enabled: songContextMenu.contextTrack !== null,
                triggered: function() {
                    if (songContextMenu.contextTrack)
                        root.requestAddTrackToPlaylist(songContextMenu.contextTrack.id, songContextMenu.contextTrack.title)
                }
            },
            { separator: true },
            {
                text: qsTr("Go to Artist"),
                enabled: songContextMenu.contextTrack !== null && !!(songContextMenu.contextTrack.artist && songContextMenu.contextTrack.artist.length > 0),
                triggered: function() {
                    if (songContextMenu.contextTrack && songContextMenu.contextTrack.artist)
                        root.openArtist(songContextMenu.contextTrack.artist)
                }
            },
            {
                text: qsTr("Go to Album"),
                enabled: songContextMenu.contextTrack !== null && !!(songContextMenu.contextTrack.album && songContextMenu.contextTrack.album.length > 0),
                triggered: function() {
                    if (songContextMenu.contextTrack && songContextMenu.contextTrack.album)
                        root.openAlbum(songContextMenu.contextTrack.album)
                }
            },
            { separator: true },
            {
                text: songContextMenu.revealInFileManagerText,
                enabled: songContextMenu.contextTrack !== null && !!songContextMenu.contextTrack.absolutePath,
                triggered: function() {
                    if (songContextMenu.contextTrack && songContextMenu.contextTrack.absolutePath)
                        player.revealInFileManager(songContextMenu.contextTrack.absolutePath)
                }
            }
        ]
    }

    Component.onCompleted: refreshSearch()

    ColumnLayout {
        anchors.fill: parent
        spacing: 12

        // Live search input
        RowLayout {
            Layout.fillWidth: true
            spacing: 8

            TextField {
                id: searchField
                Layout.fillWidth: true
                placeholderText: qsTr("Instant search songs, playlists, artists, albums... (Ctrl/Cmd+F)")
                font.pixelSize: 14
                Accessible.role: Accessible.EditableText
                Accessible.name: qsTr("Search library")
                onTextChanged: root.refreshSearch()
            }

            Button {
                visible: searchField.text.length > 0
                text: qsTr("Clear")
                Accessible.role: Accessible.Button
                Accessible.name: qsTr("Clear search query")
                onClicked: {
                    searchField.text = ""
                    searchField.forceActiveFocus()
                }
            }
        }

        // Filter chips (Lossless + Duration)
        Flow {
            Layout.fillWidth: true
            spacing: 8

            Button {
                text: qsTr("Lossless Only (FLAC/WAV)")
                checkable: true
                checked: root.losslessOnly
                highlighted: root.losslessOnly
                onClicked: {
                    root.losslessOnly = !root.losslessOnly
                    root.refreshSearch()
                }
            }

            Repeater {
                model: [
                    { label: qsTr("Any Duration"), preset: 0 },
                    { label: qsTr("< 3 min"), preset: 1 },
                    { label: qsTr("3–6 min"), preset: 2 },
                    { label: qsTr("> 6 min"), preset: 3 }
                ]
                delegate: Button {
                    required property var modelData
                    text: modelData.label
                    highlighted: root.durationPreset === modelData.preset
                    onClicked: {
                        root.durationPreset = modelData.preset
                        root.refreshSearch()
                    }
                }
            }
        }

        // Category selector + live latency summary
        RowLayout {
            Layout.fillWidth: true
            spacing: 6

            Flow {
                Layout.fillWidth: true
                spacing: 6

                Repeater {
                    model: [
                        qsTr("All"),
                        qsTr("Songs (%1)").arg(root.totalSongsCount),
                        qsTr("Playlists (%1)").arg(root.resultPlaylists.length),
                        qsTr("Artists (%1)").arg(root.resultArtists.length),
                        qsTr("Albums (%1)").arg(root.resultAlbums.length)
                    ]
                    delegate: Button {
                        required property int index
                        required property string modelData
                        text: modelData
                        highlighted: root.categoryTab === index
                        onClicked: root.categoryTab = index
                    }
                }
            }

            Label {
                visible: !root.isCompact
                text: qsTr("%1 ms").arg(root.elapsedMs.toFixed(2))
                color: root.theme.accentBright
                font.pixelSize: 12
                font.family: "monospace"
            }
        }

        // Categorized results scroll area
        Flickable {
            id: resultsFlick
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            contentWidth: width
            contentHeight: resultsCol.implicitHeight + 16
            boundsBehavior: Flickable.StopAtBounds
            rebound: Transition { NumberAnimation { properties: "x,y"; duration: 420; easing.type: Easing.OutQuint } }
            Component.onCompleted: ScrollPhysics.installOverscrollFilter(resultsFlick)
            ScrollBar.vertical: OverlayScrollBar {
                policy: resultsFlick.contentHeight + resultsFlick.topMargin + resultsFlick.bottomMargin > resultsFlick.height + 0.5
                    ? ScrollBar.AsNeeded
                    : ScrollBar.AlwaysOff
            }

            ColumnLayout {
                id: resultsCol
                width: resultsFlick.width
                spacing: 16

                // Empty state
                Rectangle {
                    visible: root.resultSongs.length === 0
                             && root.resultPlaylists.length === 0
                             && root.resultArtists.length === 0
                             && root.resultAlbums.length === 0
                    Layout.fillWidth: true
                    implicitHeight: 120
                    radius: 10
                    color: root.theme.bgPanel
                    border.color: root.theme.borderGlass

                    Label {
                        anchors.centerIn: parent
                        text: player.libraryTrackCount === 0
                              ? qsTr("Add a music folder in Library to start searching.")
                              : qsTr("No matching songs, playlists, artists, or albums for current filters.")
                        color: root.theme.textSecondary
                        font.pixelSize: 13
                    }
                }

                // PLAYLISTS SECTION
                ColumnLayout {
                    visible: (root.categoryTab === 0 || root.categoryTab === 2) && root.resultPlaylists.length > 0
                    Layout.fillWidth: true
                    spacing: 6

                    Label {
                        text: qsTr("Playlists (%1)").arg(root.resultPlaylists.length)
                        color: root.theme.textPrimary
                        font.pixelSize: 15
                        font.weight: Font.DemiBold
                    }

                    Flow {
                        Layout.fillWidth: true
                        spacing: 8

                        Repeater {
                            model: root.categoryTab === 0 ? root.resultPlaylists.slice(0, 8) : root.resultPlaylists
                            delegate: Rectangle {
                                required property var modelData
                                radius: 8
                                color: plHitMouse.containsMouse ? root.theme.bgHover : root.theme.bgChip
                                border.color: root.theme.borderGlass
                                implicitWidth: Math.min(resultsCol.width, Math.max(180, plHitRow.implicitWidth + 24))
                                implicitHeight: 46

                                MouseArea {
                                    id: plHitMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.openPlaylist(modelData.id)
                                }

                                RowLayout {
                                    id: plHitRow
                                    anchors.fill: parent
                                    anchors.leftMargin: 12
                                    anchors.rightMargin: 8
                                    spacing: 8

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 1

                                        Label {
                                            text: modelData.name
                                            color: root.theme.textPrimary
                                            font.pixelSize: 13
                                            font.weight: Font.Medium
                                            elide: Text.ElideRight
                                        }

                                        Label {
                                            text: qsTr("%1 tracks").arg(modelData.trackCount)
                                            color: root.theme.textSecondary
                                            font.pixelSize: 11
                                        }
                                    }

                                    ToolButton {
                                        text: "▶"
                                        implicitWidth: 28
                                        implicitHeight: 28
                                        Accessible.role: Accessible.Button
                                        Accessible.name: qsTr("Play playlist %1").arg(modelData.name)
                                        onClicked: player.playPlaylist(modelData.id, 0, false)
                                    }
                                }
                            }
                        }
                    }
                }

                // ARTISTS SECTION
                ColumnLayout {
                    visible: (root.categoryTab === 0 || root.categoryTab === 3) && root.resultArtists.length > 0
                    Layout.fillWidth: true
                    spacing: 6

                    Label {
                        text: qsTr("Artists (%1)").arg(root.resultArtists.length)
                        color: root.theme.textPrimary
                        font.pixelSize: 15
                        font.weight: Font.DemiBold
                    }

                    Flow {
                        Layout.fillWidth: true
                        spacing: 8

                        Repeater {
                            model: root.categoryTab === 0 ? root.resultArtists.slice(0, 12) : root.resultArtists
                            delegate: Rectangle {
                                required property var modelData
                                radius: 18
                                color: artHitMouse.containsMouse ? root.theme.navSelected : root.theme.bgChip
                                border.color: root.theme.borderGlass
                                implicitWidth: artHitRow.implicitWidth + 24
                                implicitHeight: 38

                                MouseArea {
                                    id: artHitMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.openArtist(modelData.artist)
                                }

                                RowLayout {
                                    id: artHitRow
                                    anchors.centerIn: parent
                                    spacing: 8

                                    Label {
                                        text: modelData.artist
                                        color: root.theme.textPrimary
                                        font.pixelSize: 13
                                        font.weight: Font.Medium
                                    }

                                    Label {
                                        text: qsTr("(%1)").arg(modelData.trackCount)
                                        color: root.theme.textSecondary
                                        font.pixelSize: 11
                                    }
                                }
                            }
                        }
                    }
                }

                // ALBUMS SECTION
                ColumnLayout {
                    visible: (root.categoryTab === 0 || root.categoryTab === 4) && root.resultAlbums.length > 0
                    Layout.fillWidth: true
                    spacing: 6

                    Label {
                        text: qsTr("Albums (%1)").arg(root.resultAlbums.length)
                        color: root.theme.textPrimary
                        font.pixelSize: 15
                        font.weight: Font.DemiBold
                    }

                    Flow {
                        Layout.fillWidth: true
                        spacing: 8

                        Repeater {
                            model: root.categoryTab === 0 ? root.resultAlbums.slice(0, 10) : root.resultAlbums
                            delegate: Rectangle {
                                required property var modelData
                                width: root.isCompact ? Math.floor((resultsCol.width - 8) / 2) : 220
                                height: 64
                                radius: 8
                                color: albHitMouse.containsMouse ? root.theme.bgHover : root.theme.bgChip
                                border.color: root.theme.borderGlass

                                MouseArea {
                                    id: albHitMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.openAlbum(modelData.album)
                                }

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.margins: 8
                                    spacing: 8

                                    Rectangle {
                                        Layout.preferredWidth: 44
                                        Layout.preferredHeight: 44
                                        radius: 6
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
                                            text: "♫"
                                            color: root.theme.textMuted
                                            font.pixelSize: 18
                                            Accessible.ignored: true
                                        }
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 2

                                        Label {
                                            Layout.fillWidth: true
                                            text: modelData.album
                                            color: root.theme.textPrimary
                                            font.pixelSize: 13
                                            font.weight: Font.Medium
                                            elide: Text.ElideRight
                                        }

                                        Label {
                                            Layout.fillWidth: true
                                            text: qsTr("%1 • %2 tracks").arg(modelData.artist).arg(modelData.trackCount)
                                            color: root.theme.textSecondary
                                            font.pixelSize: 11
                                            elide: Text.ElideRight
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // SONGS SECTION
                ColumnLayout {
                    visible: (root.categoryTab === 0 || root.categoryTab === 1) && root.resultSongs.length > 0
                    Layout.fillWidth: true
                    spacing: 4

                    Label {
                        text: root.totalSongsCount > root.resultSongs.length
                              ? qsTr("Songs (showing %1 of %2)").arg(root.resultSongs.length).arg(root.totalSongsCount)
                              : qsTr("Songs (%1)").arg(root.totalSongsCount)
                        color: root.theme.textPrimary
                        font.pixelSize: 15
                        font.weight: Font.DemiBold
                        Layout.bottomMargin: 2
                    }

                    Repeater {
                        model: root.resultSongs
                        delegate: Rectangle {
                            id: searchSongRow
                            required property int index
                            required property var modelData
                            Layout.fillWidth: true
                            implicitHeight: root.isCompact ? 60 : 48
                            radius: 8
                            readonly property bool isCurrent: player.currentFilePath === modelData.absolutePath
                            readonly property bool isContextTarget: songContextMenu.opened && songContextMenu.contextIndex === index
                            color: isCurrent ? root.theme.navSelected : ((sMouse.containsMouse || sMouse.pressed || isContextTarget) ? root.theme.bgHover : "transparent")
                            border.color: (isCurrent || isContextTarget) ? root.theme.borderAccent : "transparent"
                            border.width: 1

                            Accessible.role: Accessible.ListItem
                            Accessible.name: qsTr("%1 by %2, %3").arg(modelData.title).arg(modelData.artist).arg(modelData.format)

                            MouseArea {
                                id: sMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                cursorShape: Qt.PointingHandCursor
                                onClicked: function(mouse) {
                                    if (mouse.button === Qt.RightButton) {
                                        root.openSongContextMenu(searchSongRow.index, modelData, sMouse, mouse.x, mouse.y)
                                    } else {
                                        root.playSearchSongAt(searchSongRow.index)
                                    }
                                }
                            }

                            TapHandler {
                                acceptedDevices: PointerDevice.TouchScreen
                                gesturePolicy: TapHandler.DragThreshold
                                grabPermissions: PointerHandler.ApprovesTakeOverByAnything
                                longPressThreshold: 0.5
                                onLongPressed: {
                                    root.openSongContextMenu(searchSongRow.index, modelData, sMouse, point.position.x, point.position.y)
                                }
                            }

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 10
                                anchors.rightMargin: 8
                                spacing: 10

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
                                        text: "♪"
                                        color: root.theme.textMuted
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
                                        color: isCurrent ? root.theme.textAccent : root.theme.textPrimary
                                        font.pixelSize: 13
                                        font.weight: Font.Medium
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

                                Rectangle {
                                    visible: !root.isCompact
                                    radius: 4
                                    color: modelData.lossless ? root.theme.badgeLosslessBg : root.theme.badgeFormatBg
                                    implicitWidth: sFmt.implicitWidth + 10
                                    implicitHeight: sFmt.implicitHeight + 4

                                    Label {
                                        id: sFmt
                                        anchors.centerIn: parent
                                        text: modelData.format
                                        color: modelData.lossless ? root.theme.badgeLosslessText : root.theme.badgeFormatText
                                        font.pixelSize: 10
                                        font.weight: Font.Medium
                                    }
                                }

                                Label {
                                    text: root.formatTimeFn(modelData.durationSecs)
                                    color: root.theme.textSecondary
                                    font.pixelSize: 12
                                    font.family: "monospace"
                                }

                                ToolButton {
                                    id: searchCompactMenuBtn
                                    visible: root.isCompact
                                    text: "⋯"
                                    implicitWidth: 36
                                    implicitHeight: 36
                                    font.pixelSize: 16
                                    Accessible.role: Accessible.Button
                                    Accessible.name: qsTr("More options for %1").arg(modelData.title)
                                    onClicked: root.openSongContextMenu(searchSongRow.index, modelData, searchCompactMenuBtn, 0, searchCompactMenuBtn.height)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
