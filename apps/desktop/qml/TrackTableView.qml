import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Music.Player

Item {
    id: root

    required property var player
    required property var theme
    required property bool isCompact
    required property var songsModel
    required property var formatTimeFn

    property string sortKey: "default" // "default", "title", "artist", "album", "format", "duration"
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
            if (sortKey === "title") {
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
        return sortAscending ? "  ↑" : "  ↓"
    }

    // Clickable, sortable column header label
    component HeaderCell: Item {
        id: cell
        property string label: ""
        property string key: ""
        property string accessibleName: ""
        property int align: Text.AlignLeft
        readonly property bool sorted: root.sortKey === key

        implicitHeight: 30
        activeFocusOnTab: true
        Accessible.role: Accessible.ColumnHeader
        Accessible.name: accessibleName
        Accessible.onPressAction: root.toggleSort(key)
        Keys.onSpacePressed: root.toggleSort(key)
        Keys.onReturnPressed: root.toggleSort(key)

        Label {
            anchors.fill: parent
            verticalAlignment: Text.AlignVCenter
            horizontalAlignment: cell.align
            text: cell.label.toUpperCase() + root.sortIndicator(cell.key)
            color: cell.sorted ? root.theme.accentBright : (headerMouse.containsMouse ? root.theme.textSecondary : root.theme.textMuted)
            font.pixelSize: 11
            font.weight: Font.DemiBold
            font.letterSpacing: 1.0
            elide: Text.ElideRight
        }

        Rectangle {
            anchors.fill: parent
            anchors.margins: -2
            radius: 4
            color: "transparent"
            border.color: root.theme.focusRing
            border.width: 2
            visible: cell.activeFocus
        }

        MouseArea {
            id: headerMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: root.toggleSort(cell.key)
        }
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

    ActionMenu {
        id: rowContextMenu
        theme: root.theme
        property int contextIndex: -1
        property var contextTrack: null
        headerTitle: contextTrack ? (contextTrack.title || "") : ""
        headerSubtitle: contextTrack ? (contextTrack.artist || "") : ""
        headerArtworkUrl: contextTrack ? (contextTrack.artworkUrl || "") : ""
        items: [
            {
                text: qsTr("Play"),
                enabled: rowContextMenu.contextIndex >= 0,
                triggered: function() { root.playSortedAt(rowContextMenu.contextIndex) }
            },
            { separator: true },
            {
                text: qsTr("Play Next"),
                enabled: rowContextMenu.contextTrack !== null,
                triggered: function() {
                    if (rowContextMenu.contextTrack)
                        player.playNext(rowContextMenu.contextTrack.id)
                }
            },
            {
                text: qsTr("Add to Up Next Queue"),
                enabled: rowContextMenu.contextTrack !== null,
                triggered: function() {
                    if (rowContextMenu.contextTrack)
                        player.addToQueue(rowContextMenu.contextTrack.id)
                }
            },
            {
                text: qsTr("Add to Playlist..."),
                enabled: rowContextMenu.contextTrack !== null,
                triggered: function() {
                    if (rowContextMenu.contextTrack)
                        root.addToPlaylistRequested(rowContextMenu.contextTrack.id, rowContextMenu.contextTrack.title)
                }
            },
            { separator: true },
            {
                text: qsTr("Go to Artist"),
                enabled: rowContextMenu.contextTrack !== null && !!(rowContextMenu.contextTrack.artist && rowContextMenu.contextTrack.artist.length > 0),
                triggered: function() {
                    if (rowContextMenu.contextTrack && rowContextMenu.contextTrack.artist)
                        root.openArtistRequested(rowContextMenu.contextTrack.artist)
                }
            },
            {
                text: qsTr("Go to Album"),
                enabled: rowContextMenu.contextTrack !== null && !!(rowContextMenu.contextTrack.album && rowContextMenu.contextTrack.album.length > 0),
                triggered: function() {
                    if (rowContextMenu.contextTrack && rowContextMenu.contextTrack.album)
                        root.openAlbumRequested(rowContextMenu.contextTrack.album)
                }
            },
            { separator: true },
            {
                text: rowContextMenu.revealInFileManagerText,
                enabled: rowContextMenu.contextTrack !== null && !!rowContextMenu.contextTrack.absolutePath,
                triggered: function() {
                    if (rowContextMenu.contextTrack && rowContextMenu.contextTrack.absolutePath)
                        player.revealInFileManager(rowContextMenu.contextTrack.absolutePath)
                }
            }
        ]
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // Desktop table column header: quiet uppercase labels over a hairline
        Item {
            visible: !root.isCompact
            Layout.fillWidth: true
            Layout.preferredHeight: 34

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 12
                anchors.rightMargin: 14
                spacing: 12

                HeaderCell {
                    Layout.fillWidth: true
                    Layout.preferredWidth: 220
                    label: qsTr("Title")
                    key: "title"
                    accessibleName: qsTr("Sort by title")
                }

                HeaderCell {
                    Layout.fillWidth: true
                    Layout.preferredWidth: 140
                    label: qsTr("Artist")
                    key: "artist"
                    accessibleName: qsTr("Sort by artist")
                }

                HeaderCell {
                    Layout.fillWidth: true
                    Layout.preferredWidth: 150
                    label: qsTr("Album")
                    key: "album"
                    accessibleName: qsTr("Sort by album")
                }

                HeaderCell {
                    Layout.preferredWidth: 56
                    label: qsTr("Format")
                    key: "format"
                    align: Text.AlignHCenter
                    accessibleName: qsTr("Sort by audio format")
                }

                HeaderCell {
                    Layout.preferredWidth: 48
                    label: qsTr("Time")
                    key: "duration"
                    align: Text.AlignRight
                    accessibleName: qsTr("Sort by duration")
                }
            }

            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 1
                color: root.theme.borderSubtle
            }
        }

        // Dense desktop table rows / Touch-friendly mobile list
        ListView {
            id: trackListView
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.topMargin: root.isCompact ? 0 : 6
            clip: true
            // Breathing room under the last item, which scrolls up to the transport bar
            bottomMargin: 16
            spacing: root.isCompact ? 4 : 2
            cacheBuffer: 960
            reuseItems: true
            model: root.sortedSongs
            keyNavigationEnabled: true
            activeFocusOnTab: true
            boundsBehavior: Flickable.StopAtBounds
            rebound: Transition { NumberAnimation { properties: "x,y"; duration: 420; easing.type: Easing.OutQuint } }
            Component.onCompleted: ScrollPhysics.installOverscrollFilter(trackListView)
            ScrollBar.vertical: OverlayScrollBar {
                policy: trackListView.contentHeight + trackListView.topMargin + trackListView.bottomMargin > trackListView.height + 0.5
                    ? ScrollBar.AsNeeded
                    : ScrollBar.AlwaysOff
            }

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
                height: root.isCompact ? 64 : 48
                radius: root.theme.radiusMd

                readonly property bool isCurrent: player.currentFilePath === modelData.absolutePath
                readonly property bool isFocusedRow: trackListView.activeFocus && trackListView.currentIndex === index
                readonly property bool isContextTarget: rowContextMenu.opened && rowContextMenu.contextIndex === index

                color: isCurrent
                    ? root.theme.navSelected
                    : ((rowMouse.containsMouse || rowMouse.pressed || isContextTarget) ? root.theme.bgHover : "transparent")
                border.color: isContextTarget
                    ? root.theme.borderAccent
                    : (isFocusedRow ? root.theme.focusRing : "transparent")
                border.width: (isContextTarget || isFocusedRow) ? 1 : 0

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
                }

                TapHandler {
                    acceptedDevices: PointerDevice.TouchScreen
                    gesturePolicy: TapHandler.DragThreshold
                    grabPermissions: PointerHandler.ApprovesTakeOverByAnything
                    longPressThreshold: 0.5
                    onLongPressed: {
                        trackListView.currentIndex = rowItem.index
                        root.openRowContextMenu(rowItem.index, modelData, rowMouse, point.position.x, point.position.y)
                    }
                }

                // Only instantiate the active layout (desktop vs compact) so mobile rows
                // never allocate hidden desktop ArtworkImage / MultiEffect / Labels.
                Loader {
                    anchors.fill: parent
                    sourceComponent: root.isCompact ? compactRowComponent : desktopRowComponent
                }
            }
        }
    }

    Component {
        id: desktopRowComponent

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 12
            anchors.rightMargin: 14
            spacing: 12

            readonly property var rowData: parent && parent.parent ? parent.parent.modelData : null
            readonly property bool isCurrent: parent && parent.parent ? parent.parent.isCurrent : false

            RowLayout {
                Layout.fillWidth: true
                Layout.preferredWidth: 220
                spacing: 12

                ArtworkImage {
                    Layout.preferredWidth: 34
                    Layout.preferredHeight: 34
                    theme: root.theme
                    source: rowData ? (rowData.artworkUrl || "") : ""
                    radius: 7
                    sourceSize: 96

                    Rectangle {
                        anchors.fill: parent
                        visible: isCurrent
                        radius: 7
                        color: Qt.rgba(0, 0, 0, 0.55)

                        EqBars {
                            anchors.centerIn: parent
                            width: 14
                            height: 12
                            color: root.theme.accentBright
                            running: isCurrent && player.playing
                        }
                    }
                }

                Label {
                    Layout.fillWidth: true
                    text: rowData ? rowData.title : ""
                    color: isCurrent ? root.theme.textAccent : root.theme.textPrimary
                    font.pixelSize: 13
                    font.weight: isCurrent ? Font.DemiBold : Font.Medium
                    elide: Text.ElideRight
                }
            }

            Label {
                Layout.fillWidth: true
                Layout.preferredWidth: 140
                text: rowData ? rowData.artist : ""
                color: root.theme.textSecondary
                font.pixelSize: 13
                elide: Text.ElideRight
            }

            Label {
                Layout.fillWidth: true
                Layout.preferredWidth: 150
                text: rowData ? rowData.album : ""
                color: root.theme.textSecondary
                font.pixelSize: 13
                elide: Text.ElideRight
            }

            Item {
                Layout.preferredWidth: 56
                Layout.fillHeight: true

                Rectangle {
                    anchors.centerIn: parent
                    width: fmtLbl.implicitWidth + 14
                    height: 20
                    radius: 10
                    color: rowData && rowData.lossless ? root.theme.badgeLosslessBg : root.theme.badgeFormatBg

                    Label {
                        id: fmtLbl
                        anchors.centerIn: parent
                        text: rowData ? rowData.format : ""
                        color: rowData && rowData.lossless ? root.theme.badgeLosslessText : root.theme.badgeFormatText
                        font.pixelSize: 10
                        font.weight: Font.Bold
                        font.letterSpacing: 0.6
                    }
                }
            }

            Label {
                Layout.preferredWidth: 48
                text: rowData ? root.formatTimeFn(rowData.durationSecs) : ""
                color: root.theme.textMuted
                font.pixelSize: 12
                font.features: { "tnum": 1 }
                horizontalAlignment: Text.AlignRight
            }
        }
    }

    Component {
        id: compactRowComponent

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 10
            anchors.rightMargin: 8
            spacing: 10

            readonly property var rowHost: parent ? parent.parent : null
            readonly property var rowData: rowHost ? rowHost.modelData : null
            readonly property int rowIndex: rowHost ? rowHost.index : -1
            readonly property bool isCurrent: rowHost ? rowHost.isCurrent : false

            ArtworkImage {
                Layout.preferredWidth: 44
                Layout.preferredHeight: 44
                theme: root.theme
                source: rowData ? (rowData.artworkUrl || "") : ""
                radius: 8
                sourceSize: 128
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 2

                Label {
                    Layout.fillWidth: true
                    text: rowData ? rowData.title : ""
                    color: isCurrent ? root.theme.textAccent : root.theme.textPrimary
                    font.pixelSize: 14
                    font.weight: isCurrent ? Font.DemiBold : Font.Medium
                    elide: Text.ElideRight
                }

                Label {
                    Layout.fillWidth: true
                    text: rowData ? qsTr("%1 • %2").arg(rowData.artist).arg(root.formatTimeFn(rowData.durationSecs)) : ""
                    color: root.theme.textSecondary
                    font.pixelSize: 12
                    elide: Text.ElideRight
                }
            }

            IconButton {
                id: compactMenuBtn
                theme: root.theme
                size: 40
                icon: "more"
                tooltip: rowData ? qsTr("More options for %1").arg(rowData.title) : ""
                onClicked: {
                    if (rowIndex >= 0 && rowData) {
                        trackListView.currentIndex = rowIndex
                        root.openRowContextMenu(rowIndex, rowData, compactMenuBtn, 0, compactMenuBtn.height)
                    }
                }
            }
        }
    }
}
