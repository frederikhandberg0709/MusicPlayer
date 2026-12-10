import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Item {
    id: root

    required property var player
    required property var theme
    required property bool isCompact
    required property var songsModel
    required property var formatTimeFn

    property string sortKey: "default" // "default", "track", "title", "artist", "album", "format", "duration"
    property bool sortAscending: true

    signal addToPlaylistRequested(string trackId, string trackTitle)
    signal openArtistRequested(string artist)
    signal openAlbumRequested(string album)

    readonly property var sortedSongs: {
        var list = (root.songsModel || []).slice()
        if (sortKey === "default")
            return list

        var dir = sortAscending ? 1 : -1
        list.sort(function(a, b) {
            var cmp = 0
            if (sortKey === "track") {
                var an = a.trackNumber || 0
                var bn = b.trackNumber || 0
                cmp = an - bn
                if (cmp === 0)
                    cmp = (a.title || "").localeCompare(b.title || "")
            } else if (sortKey === "title") {
                cmp = (a.title || "").localeCompare(b.title || "")
            } else if (sortKey === "artist") {
                cmp = (a.artist || "").localeCompare(b.artist || "")
                if (cmp === 0)
                    cmp = (a.album || "").localeCompare(b.album || "")
            } else if (sortKey === "album") {
                cmp = (a.album || "").localeCompare(b.album || "")
                if (cmp === 0)
                    cmp = (a.trackNumber || 0) - (b.trackNumber || 0)
            } else if (sortKey === "format") {
                cmp = (a.format || "").localeCompare(b.format || "")
            } else if (sortKey === "duration") {
                cmp = (a.durationSecs || 0) - (b.durationSecs || 0)
            }
            return cmp * dir
        })
        return list
    }

    function toggleSort(key) {
        if (sortKey === key) {
            sortAscending = !sortAscending
        } else {
            sortKey = key
            sortAscending = true
        }
    }

    function sortIndicator(key) {
        if (sortKey !== key)
            return ""
        return sortAscending ? " ▲" : " ▼"
    }

    function playSortedAt(idx) {
        var list = root.sortedSongs
        if (idx < 0 || idx >= list.length)
            return
        var ids = []
        for (var i = 0; i < list.length; i++) {
            ids.push(list[i].id)
        }
        player.playTrackList(JSON.stringify(ids), idx)
    }

    function openRowContextMenu(idx, track, sourceItem, x, y) {
        if (!track)
            return
        rowContextMenu.contextIndex = idx
        rowContextMenu.contextTrack = track
        if (sourceItem !== undefined && sourceItem !== null) {
            rowContextMenu.popup(sourceItem, x, y)
        } else {
            rowContextMenu.popup()
        }
    }

    Menu {
        id: rowContextMenu
        popupType: Popup.Native
        property int contextIndex: -1
        property var contextTrack: null

        onClosed: {
            contextIndex = -1
        }

        MenuItem {
            text: qsTr("Play")
            enabled: rowContextMenu.contextIndex >= 0
            onTriggered: root.playSortedAt(rowContextMenu.contextIndex)
        }

        MenuSeparator {}

        MenuItem {
            text: qsTr("Play Next")
            enabled: rowContextMenu.contextTrack !== null
            onTriggered: {
                if (rowContextMenu.contextTrack)
                    player.playNext(rowContextMenu.contextTrack.id)
            }
        }

        MenuItem {
            text: qsTr("Add to Up Next Queue")
            enabled: rowContextMenu.contextTrack !== null
            onTriggered: {
                if (rowContextMenu.contextTrack)
                    player.addToQueue(rowContextMenu.contextTrack.id)
            }
        }

        MenuItem {
            text: qsTr("Add to Playlist...")
            enabled: rowContextMenu.contextTrack !== null
            onTriggered: {
                if (rowContextMenu.contextTrack)
                    root.addToPlaylistRequested(rowContextMenu.contextTrack.id, rowContextMenu.contextTrack.title)
            }
        }

        MenuSeparator {}

        MenuItem {
            text: qsTr("Go to Artist")
            enabled: rowContextMenu.contextTrack !== null && !!(rowContextMenu.contextTrack.artist && rowContextMenu.contextTrack.artist.length > 0)
            onTriggered: {
                if (rowContextMenu.contextTrack && rowContextMenu.contextTrack.artist)
                    root.openArtistRequested(rowContextMenu.contextTrack.artist)
            }
        }

        MenuItem {
            text: qsTr("Go to Album")
            enabled: rowContextMenu.contextTrack !== null && !!(rowContextMenu.contextTrack.album && rowContextMenu.contextTrack.album.length > 0)
            onTriggered: {
                if (rowContextMenu.contextTrack && rowContextMenu.contextTrack.album)
                    root.openAlbumRequested(rowContextMenu.contextTrack.album)
            }
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // Desktop dense table column header bar
        Rectangle {
            visible: !root.isCompact
            Layout.fillWidth: true
            Layout.preferredHeight: 34
            color: root.theme.bgHeader
            border.color: root.theme.borderSubtle
            border.width: 1
            radius: 6

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 10
                anchors.rightMargin: 8
                spacing: 8

                ToolButton {
                    Layout.preferredWidth: 38
                    text: "#" + root.sortIndicator("track")
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                    Accessible.role: Accessible.ColumnHeader
                    Accessible.name: qsTr("Sort by track number")
                    onClicked: root.toggleSort("track")
                }

                ToolButton {
                    Layout.fillWidth: true
                    Layout.preferredWidth: 220
                    text: qsTr("Title") + root.sortIndicator("title")
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                    Accessible.role: Accessible.ColumnHeader
                    Accessible.name: qsTr("Sort by title")
                    onClicked: root.toggleSort("title")
                }

                ToolButton {
                    Layout.fillWidth: true
                    Layout.preferredWidth: 140
                    text: qsTr("Artist") + root.sortIndicator("artist")
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                    Accessible.role: Accessible.ColumnHeader
                    Accessible.name: qsTr("Sort by artist")
                    onClicked: root.toggleSort("artist")
                }

                ToolButton {
                    Layout.fillWidth: true
                    Layout.preferredWidth: 150
                    text: qsTr("Album") + root.sortIndicator("album")
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                    Accessible.role: Accessible.ColumnHeader
                    Accessible.name: qsTr("Sort by album")
                    onClicked: root.toggleSort("album")
                }

                ToolButton {
                    Layout.preferredWidth: 64
                    text: qsTr("Fmt") + root.sortIndicator("format")
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                    Accessible.role: Accessible.ColumnHeader
                    Accessible.name: qsTr("Sort by audio format")
                    onClicked: root.toggleSort("format")
                }

                ToolButton {
                    Layout.preferredWidth: 58
                    text: qsTr("Time") + root.sortIndicator("duration")
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                    Accessible.role: Accessible.ColumnHeader
                    Accessible.name: qsTr("Sort by duration")
                    onClicked: root.toggleSort("duration")
                }
            }
        }

        // Dense desktop table rows / Touch-friendly mobile list
        ListView {
            id: trackListView
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.topMargin: root.isCompact ? 0 : 4
            clip: true
            spacing: root.isCompact ? 6 : 1
            model: root.sortedSongs
            keyNavigationEnabled: true
            activeFocusOnTab: true
            ScrollBar.vertical: ScrollBar {}

            Accessible.role: Accessible.Table
            Accessible.name: qsTr("Library tracks list, %1 songs").arg(root.sortedSongs.length)

            Keys.onReturnPressed: {
                if (currentIndex >= 0 && currentIndex < root.sortedSongs.length) {
                    root.playSortedAt(currentIndex)
                }
            }
            Keys.onEnterPressed: {
                if (currentIndex >= 0 && currentIndex < root.sortedSongs.length) {
                    root.playSortedAt(currentIndex)
                }
            }
            Keys.onMenuPressed: {
                if (currentIndex >= 0 && currentIndex < root.sortedSongs.length) {
                    var item = currentItem
                    if (item) {
                        root.openRowContextMenu(currentIndex, root.sortedSongs[currentIndex], item, item.width / 2, item.height / 2)
                    }
                }
            }

            delegate: Rectangle {
                id: rowItem
                required property int index
                required property var modelData
                width: ListView.view.width
                height: root.isCompact ? 64 : 40
                radius: root.isCompact ? 8 : 5

                readonly property bool isCurrent: player.currentFilePath === modelData.absolutePath
                readonly property bool isFocusedRow: trackListView.activeFocus && trackListView.currentIndex === index
                readonly property bool isContextTarget: rowContextMenu.opened && rowContextMenu.contextIndex === index

                color: isCurrent
                    ? root.theme.bgRowSelected
                    : ((rowMouse.containsMouse || isContextTarget)
                       ? root.theme.bgRowHover
                       : (index % 2 === 1 ? root.theme.bgRowAlt : root.theme.bgSurfaceAlt))
                border.color: isFocusedRow
                    ? root.theme.focusRing
                    : ((isCurrent || isContextTarget) ? root.theme.borderAccent : "transparent")
                border.width: (isFocusedRow || isCurrent || isContextTarget) ? 1 : 0

                Accessible.role: Accessible.Row
                Accessible.name: qsTr("%1 by %2, album %3, %4, duration %5%6")
                    .arg(modelData.title)
                    .arg(modelData.artist)
                    .arg(modelData.album)
                    .arg(modelData.format)
                    .arg(root.formatTimeFn(modelData.durationSecs))
                    .arg(isCurrent ? qsTr(", currently playing") : "")

                MouseArea {
                    id: rowMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    cursorShape: Qt.PointingHandCursor
                    onClicked: function(mouse) {
                        trackListView.currentIndex = rowItem.index
                        if (mouse.button === Qt.RightButton) {
                            root.openRowContextMenu(rowItem.index, modelData, rowMouse, mouse.x, mouse.y)
                        } else {
                            root.playSortedAt(rowItem.index)
                        }
                    }
                    onPressAndHold: function(mouse) {
                        trackListView.currentIndex = rowItem.index
                        root.openRowContextMenu(rowItem.index, modelData, rowMouse, mouse.x, mouse.y)
                    }
                }

                // DESKTOP DENSE TABLE ROW
                RowLayout {
                    visible: !root.isCompact
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 8
                    spacing: 8

                    Label {
                        Layout.preferredWidth: 38
                        text: rowItem.isCurrent
                            ? (player.playing ? "▶" : "❚❚")
                            : (modelData.trackNumber ? "" + modelData.trackNumber : "" + (rowItem.index + 1))
                        color: rowItem.isCurrent ? root.theme.accentBright : root.theme.textMuted
                        font.pixelSize: 11
                        font.family: "monospace"
                        horizontalAlignment: Text.AlignHCenter
                        Accessible.ignored: true
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        Layout.preferredWidth: 220
                        spacing: 8

                        Rectangle {
                            Layout.preferredWidth: 26
                            Layout.preferredHeight: 26
                            radius: 4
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
                                font.pixelSize: 12
                                Accessible.ignored: true
                            }
                        }

                        Label {
                            Layout.fillWidth: true
                            text: modelData.title
                            color: rowItem.isCurrent ? root.theme.textAccent : root.theme.textPrimary
                            font.pixelSize: 13
                            font.weight: rowItem.isCurrent ? Font.DemiBold : Font.Normal
                            elide: Text.ElideRight
                        }
                    }

                    Label {
                        Layout.fillWidth: true
                        Layout.preferredWidth: 140
                        text: modelData.artist
                        color: root.theme.textSecondary
                        font.pixelSize: 12
                        elide: Text.ElideRight
                    }

                    Label {
                        Layout.fillWidth: true
                        Layout.preferredWidth: 150
                        text: modelData.album
                        color: root.theme.textSecondary
                        font.pixelSize: 12
                        elide: Text.ElideRight
                    }

                    Rectangle {
                        Layout.preferredWidth: 64
                        Layout.preferredHeight: 22
                        radius: 4
                        color: modelData.lossless ? root.theme.badgeLosslessBg : root.theme.badgeFormatBg

                        Label {
                            anchors.centerIn: parent
                            text: modelData.format
                            color: modelData.lossless ? root.theme.badgeLosslessText : root.theme.badgeFormatText
                            font.pixelSize: 10
                            font.weight: Font.Medium
                        }
                    }

                    Label {
                        Layout.preferredWidth: 58
                        text: root.formatTimeFn(modelData.durationSecs)
                        color: root.theme.textSecondary
                        font.pixelSize: 12
                        font.family: "monospace"
                        horizontalAlignment: Text.AlignRight
                    }
                }

                // COMPACT / MOBILE TOUCH-FRIENDLY ROW
                RowLayout {
                    visible: root.isCompact
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 8
                    spacing: 10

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
                            text: "♪"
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
                            text: modelData.title
                            color: rowItem.isCurrent ? root.theme.textAccent : root.theme.textPrimary
                            font.pixelSize: 14
                            font.weight: rowItem.isCurrent ? Font.DemiBold : Font.Medium
                            elide: Text.ElideRight
                        }

                        Label {
                            Layout.fillWidth: true
                            text: qsTr("%1 • %2").arg(modelData.artist).arg(root.formatTimeFn(modelData.durationSecs))
                            color: root.theme.textSecondary
                            font.pixelSize: 12
                            elide: Text.ElideRight
                        }
                    }

                    ToolButton {
                        id: compactMenuBtn
                        text: "⋯"
                        implicitWidth: 40
                        implicitHeight: 40
                        font.pixelSize: 16
                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("More options for %1").arg(modelData.title)
                        onClicked: {
                            trackListView.currentIndex = rowItem.index
                            root.openRowContextMenu(rowItem.index, modelData, compactMenuBtn, 0, compactMenuBtn.height)
                        }
                    }
                }
            }
        }
    }
}
