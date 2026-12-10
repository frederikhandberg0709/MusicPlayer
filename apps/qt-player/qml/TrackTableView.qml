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

                Label {
                    Layout.preferredWidth: 126
                    text: qsTr("Actions")
                    color: root.theme.textMuted
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                    horizontalAlignment: Text.AlignRight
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

            delegate: Rectangle {
                id: rowItem
                required property int index
                required property var modelData
                width: ListView.view.width
                height: root.isCompact ? 64 : 40
                radius: root.isCompact ? 8 : 5

                readonly property bool isCurrent: player.currentFilePath === modelData.absolutePath
                readonly property bool isFocusedRow: trackListView.activeFocus && trackListView.currentIndex === index

                color: isCurrent
                    ? root.theme.bgRowSelected
                    : (rowMouse.containsMouse
                       ? root.theme.bgRowHover
                       : (index % 2 === 1 ? root.theme.bgRowAlt : root.theme.bgSurfaceAlt))
                border.color: isFocusedRow
                    ? root.theme.focusRing
                    : (isCurrent ? root.theme.borderAccent : "transparent")
                border.width: (isFocusedRow || isCurrent) ? 1 : 0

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
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        trackListView.currentIndex = rowItem.index
                        root.playSortedAt(rowItem.index)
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

                    RowLayout {
                        Layout.preferredWidth: 126
                        spacing: 2

                        ToolButton {
                            text: qsTr("Next")
                            implicitHeight: 26
                            font.pixelSize: 11
                            ToolTip.visible: hovered
                            ToolTip.text: qsTr("Play Next")
                            Accessible.role: Accessible.Button
                            Accessible.name: qsTr("Play %1 next").arg(modelData.title)
                            onClicked: player.playNext(modelData.id)
                        }

                        ToolButton {
                            text: "+Q"
                            implicitHeight: 26
                            font.pixelSize: 11
                            ToolTip.visible: hovered
                            ToolTip.text: qsTr("Add to Up Next Queue")
                            Accessible.role: Accessible.Button
                            Accessible.name: qsTr("Add %1 to queue").arg(modelData.title)
                            onClicked: player.addToQueue(modelData.id)
                        }

                        ToolButton {
                            text: "+Pl"
                            implicitHeight: 26
                            font.pixelSize: 11
                            ToolTip.visible: hovered
                            ToolTip.text: qsTr("Add to Virtual Playlist")
                            Accessible.role: Accessible.Button
                            Accessible.name: qsTr("Add %1 to playlist").arg(modelData.title)
                            onClicked: root.addToPlaylistRequested(modelData.id, modelData.title)
                        }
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
                        text: "+Q"
                        implicitWidth: 40
                        implicitHeight: 40
                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("Add %1 to queue").arg(modelData.title)
                        onClicked: player.addToQueue(modelData.id)
                    }

                    ToolButton {
                        text: "+Pl"
                        implicitWidth: 40
                        implicitHeight: 40
                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("Add %1 to playlist").arg(modelData.title)
                        onClicked: root.addToPlaylistRequested(modelData.id, modelData.title)
                    }
                }
            }
        }
    }
}
