import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Music.Player

// Pick library songs to add to a playlist. Same frosted sheet as "Add to playlist"
// (SheetPopup). Songs already in the playlist show an "Added" chip; tapping any
// other row adds it and the chip pops in.
SheetPopup {
    id: root

    property var songs: []
    property string playlistName: ""
    // Current playlist tracks, used to mark songs that are already in it
    property var playlistTracks: []

    signal addRequested(string trackId)

    property string filterText: ""
    property var filteredSongs: []
    // Songs added since the sheet opened
    property int addedThisSession: 0
    property string lastAddedId: ""

    // { "<track id>": count } of songs already in the playlist
    readonly property var trackCounts: {
        var counts = ({})
        for (var i = 0; i < playlistTracks.length; i++) {
            var id = playlistTracks[i].id
            if (id)
                counts[id] = (counts[id] || 0) + 1
        }
        return counts
    }

    function countIn(trackId) {
        var n = trackCounts[trackId]
        return n === undefined ? 0 : n
    }

    function updateFiltered() {
        // Every word has to match somewhere in title, artist or album.
        var terms = filterText.trim().toLowerCase().split(/\s+/).filter(function(t) { return t.length > 0 })
        if (terms.length === 0) {
            filteredSongs = songs
            return
        }
        var out = []
        for (var i = 0; i < songs.length; i++) {
            var s = songs[i]
            var hay = (s.title + " " + s.artist + " " + s.album).toLowerCase()
            var ok = true
            for (var j = 0; j < terms.length && ok; j++)
                ok = hay.indexOf(terms[j]) >= 0
            if (ok)
                out.push(s)
        }
        filteredSongs = out
    }

    function add(trackId) {
        if (!trackId || countIn(trackId) > 0)
            return
        lastAddedId = trackId
        addedThisSession += 1
        addRequested(trackId)
    }

    onSongsChanged: if (visible) updateFiltered()

    onAboutToShow: {
        searchField.text = ""
        filterText = ""
        addedThisSession = 0
        lastAddedId = ""
        updateFiltered()
        songList.positionViewAtBeginning()
    }
    onOpened: searchField.forceActiveFocus()

    // Light debounce so typing stays smooth on big libraries
    Timer {
        id: filterTimer
        interval: 90
        onTriggered: root.updateFiltered()
    }

    width: Math.min((parent ? parent.width : 520) - 32, 500)
    height: Math.min((parent ? parent.height : 640) - 48, 640)

    contentItem: ColumnLayout {
        spacing: 0
        Accessible.role: Accessible.Dialog
        Accessible.name: qsTr("Add songs to %1").arg(root.playlistName)

        // ── Header ──
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: 20
            Layout.rightMargin: 12
            Layout.topMargin: 20
            spacing: 14

            Rectangle {
                Layout.preferredWidth: 52
                Layout.preferredHeight: 52
                radius: root.theme.radiusMd
                gradient: Gradient {
                    orientation: Gradient.Vertical
                    GradientStop { position: 0.0; color: root.theme.withAlpha(root.theme.accent, root.theme.isLight ? 0.18 : 0.28) }
                    GradientStop { position: 1.0; color: root.theme.withAlpha(root.theme.accentAlt, root.theme.isLight ? 0.12 : 0.20) }
                }

                Glyph {
                    anchors.centerIn: parent
                    width: 22
                    height: 22
                    name: "playlists"
                    color: root.theme.textAccent
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 2

                Label {
                    text: qsTr("ADD SONGS TO")
                    color: root.theme.textMuted
                    font.pixelSize: 10
                    font.weight: Font.DemiBold
                    font.letterSpacing: 1.2
                }
                Label {
                    Layout.fillWidth: true
                    text: root.playlistName
                    color: root.theme.textPrimary
                    font.pixelSize: 16
                    font.weight: Font.DemiBold
                    elide: Text.ElideRight
                }
                Label {
                    Layout.fillWidth: true
                    text: root.playlistTracks.length === 1
                          ? qsTr("1 song")
                          : qsTr("%1 songs").arg(root.playlistTracks.length)
                    color: root.theme.textSecondary
                    font.pixelSize: 12
                    font.features: { "tnum": 1 }
                }
            }

            IconButton {
                theme: root.theme
                icon: "close"
                tooltip: qsTr("Close")
                tooltipShortcut: "Esc"
                size: 30
                iconSize: 14
                Layout.alignment: Qt.AlignTop
                onClicked: root.close()
            }
        }

        // ── Search ──
        Rectangle {
            Layout.fillWidth: true
            Layout.leftMargin: 16
            Layout.rightMargin: 16
            Layout.topMargin: 18
            Layout.preferredHeight: 42
            radius: 21
            color: root.theme.bgChip
            border.width: 1
            border.color: searchField.activeFocus ? root.theme.borderAccent : root.theme.borderGlass
            Behavior on border.color { ColorAnimation { duration: 120 } }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 14
                anchors.rightMargin: 8
                spacing: 8

                Glyph {
                    name: "search"
                    color: searchField.activeFocus ? root.theme.textAccent : root.theme.textMuted
                    Layout.preferredWidth: 15
                    Layout.preferredHeight: 15
                }

                TextField {
                    id: searchField
                    Layout.fillWidth: true
                    placeholderText: qsTr("Search songs, artists, albums")
                    placeholderTextColor: root.theme.textMuted
                    color: root.theme.textPrimary
                    selectionColor: root.theme.withAlpha(root.theme.accent, 0.45)
                    selectedTextColor: root.theme.textPrimary
                    font.pixelSize: 13
                    background: null
                    leftPadding: 0
                    rightPadding: 0
                    Accessible.role: Accessible.EditableText
                    Accessible.name: qsTr("Search library songs")
                    onTextChanged: {
                        root.filterText = text
                        filterTimer.restart()
                    }
                    // Enter adds the only match, handy for quick keyboard adds
                    onAccepted: if (root.filteredSongs.length === 1) root.add(root.filteredSongs[0].id)
                    Keys.onDownPressed: {
                        if (songList.count > 0) {
                            songList.currentIndex = 0
                            songList.forceActiveFocus()
                        }
                    }
                }

                IconButton {
                    visible: searchField.text.length > 0
                    theme: root.theme
                    size: 24
                    iconSize: 12
                    icon: "close"
                    tooltip: qsTr("Clear search")
                    onClicked: {
                        searchField.clear()
                        searchField.forceActiveFocus()
                    }
                }
            }
        }

        // ── Section label ──
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: 20
            Layout.rightMargin: 20
            Layout.topMargin: 16
            Layout.bottomMargin: 6

            Label {
                text: root.filterText.trim().length > 0 ? qsTr("RESULTS") : qsTr("LIBRARY")
                color: root.theme.textMuted
                font.pixelSize: 10
                font.weight: Font.DemiBold
                font.letterSpacing: 1.2
            }
            Item { Layout.fillWidth: true }
            Label {
                text: root.filteredSongs.length
                color: root.theme.textMuted
                font.pixelSize: 11
                font.features: { "tnum": 1 }
            }
        }

        // ── Song list ──
        ListView {
            id: songList
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: root.filteredSongs.length > 0
            clip: true
            spacing: 2
            leftMargin: 10
            rightMargin: 10
            bottomMargin: 4
            model: root.filteredSongs
            currentIndex: -1
            boundsBehavior: (Qt.platform.os === "ios" || Qt.platform.os === "android") ? Flickable.DragAndOvershootBounds : Flickable.StopAtBounds
            rebound: Transition { NumberAnimation { properties: "x,y"; duration: 420; easing.type: Easing.OutQuint } }
            keyNavigationEnabled: true
            Component.onCompleted: ScrollPhysics.installOverscrollFilter(songList)
            ScrollBar.vertical: OverlayScrollBar {
                policy: songList.contentHeight + songList.topMargin + songList.bottomMargin > songList.height + 0.5
                    ? ScrollBar.AsNeeded
                    : ScrollBar.AlwaysOff
            }
            Accessible.role: Accessible.List
            Accessible.name: qsTr("Library songs")

            Keys.onReturnPressed: if (currentIndex >= 0) root.add(root.filteredSongs[currentIndex].id)
            Keys.onSpacePressed: if (currentIndex >= 0) root.add(root.filteredSongs[currentIndex].id)
            Keys.onUpPressed: function(event) {
                if (currentIndex <= 0) {
                    currentIndex = -1
                    searchField.forceActiveFocus()
                } else {
                    decrementCurrentIndex()
                }
            }

            delegate: Item {
                id: row

                required property var modelData
                required property int index

                readonly property int count: root.countIn(modelData.id)
                readonly property bool contains: count > 0
                readonly property bool justAdded: root.lastAddedId === modelData.id
                readonly property bool hovered: rowMouse.containsMouse
                readonly property bool keyFocused: songList.activeFocus && songList.currentIndex === index

                width: ListView.view.width - ListView.view.leftMargin - ListView.view.rightMargin
                height: 58

                Accessible.role: Accessible.Button
                Accessible.name: contains
                    ? qsTr("%1 by %2, already in playlist").arg(modelData.title).arg(modelData.artist)
                    : qsTr("Add %1 by %2").arg(modelData.title).arg(modelData.artist)
                Accessible.onPressAction: root.add(modelData.id)

                Rectangle {
                    anchors.fill: parent
                    radius: root.theme.radiusMd
                    color: row.justAdded && row.contains ? root.theme.navSelected
                         : (rowMouse.pressed && !row.contains ? root.theme.bgPressed
                         : (row.hovered && !row.contains ? root.theme.bgHover : "transparent"))
                    border.width: row.keyFocused ? 2 : 0
                    border.color: root.theme.focusRing
                    Behavior on color { ColorAnimation { duration: 160 } }
                }

                MouseArea {
                    id: rowMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: row.contains ? Qt.ArrowCursor : Qt.PointingHandCursor
                    onClicked: root.add(row.modelData.id)
                }

                RowLayout {
                    x: 8
                    width: parent.width - 18
                    height: parent.height
                    spacing: 12

                    ArtworkImage {
                        theme: root.theme
                        source: row.modelData.artworkUrl || ""
                        radius: 6
                        sourceSize: 96
                        Layout.preferredWidth: 40
                        Layout.preferredHeight: 40
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2

                        Label {
                            Layout.fillWidth: true
                            text: row.modelData.title
                            color: root.theme.textPrimary
                            font.pixelSize: 13
                            font.weight: Font.DemiBold
                            elide: Text.ElideRight
                        }
                        Label {
                            Layout.fillWidth: true
                            text: row.modelData.album && row.modelData.album.length > 0
                                  ? qsTr("%1 · %2").arg(row.modelData.artist).arg(row.modelData.album)
                                  : row.modelData.artist
                            color: root.theme.textSecondary
                            font.pixelSize: 12
                            elide: Text.ElideRight
                        }
                    }

                    // Right side: "Added" chip, or a round + to add
                    Rectangle {
                        visible: row.contains
                        Layout.preferredHeight: 24
                        Layout.preferredWidth: addedRow.implicitWidth + 18
                        radius: 12
                        color: root.theme.badgeLosslessBg
                        Accessible.ignored: true

                        Row {
                            id: addedRow
                            anchors.centerIn: parent
                            spacing: 4

                            Glyph {
                                anchors.verticalCenter: parent.verticalCenter
                                width: 12
                                height: 12
                                strokeWidth: 2.6
                                name: "check"
                                color: root.theme.textAccent
                            }
                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: row.count > 1 ? qsTr("Added %1×").arg(row.count) : qsTr("Added")
                                color: root.theme.textAccent
                                font.pixelSize: 11
                                font.weight: Font.DemiBold
                            }
                        }

                        // Little pop when the song lands in the playlist
                        SequentialAnimation on scale {
                            running: row.justAdded && row.contains
                            NumberAnimation { from: 0.6; to: 1.0; duration: 320; easing.type: Easing.OutBack; easing.overshoot: 2.2 }
                        }
                    }

                    Rectangle {
                        visible: !row.contains
                        Layout.preferredWidth: 30
                        Layout.preferredHeight: 30
                        radius: 15
                        color: row.hovered || row.keyFocused ? root.theme.accent : root.theme.bgChip
                        border.width: 1
                        border.color: row.hovered || row.keyFocused ? "transparent" : root.theme.borderGlass
                        scale: rowMouse.pressed ? 0.9 : 1.0
                        Behavior on color { ColorAnimation { duration: 120 } }
                        Behavior on scale { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }

                        Glyph {
                            anchors.centerIn: parent
                            width: 14
                            height: 14
                            name: "plus"
                            color: row.hovered || row.keyFocused ? root.theme.textOnAccent : root.theme.textPrimary
                        }
                    }
                }
            }
        }

        // ── Empty state ──
        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: root.filteredSongs.length === 0
            spacing: 6

            Item { Layout.fillHeight: true }

            Rectangle {
                Layout.alignment: Qt.AlignHCenter
                Layout.preferredWidth: 56
                Layout.preferredHeight: 56
                Layout.bottomMargin: 8
                radius: 28
                color: root.theme.navSelected

                Glyph {
                    anchors.centerIn: parent
                    width: 24
                    height: 24
                    name: root.songs.length === 0 ? "music" : "search"
                    color: root.theme.textAccent
                }
            }
            Label {
                Layout.alignment: Qt.AlignHCenter
                text: root.songs.length === 0 ? qsTr("Your library is empty") : qsTr("No matches")
                color: root.theme.textPrimary
                font.pixelSize: 14
                font.weight: Font.DemiBold
            }
            Label {
                Layout.alignment: Qt.AlignHCenter
                Layout.maximumWidth: 280
                text: root.songs.length === 0
                      ? qsTr("Add a music folder in Settings to start building playlists.")
                      : qsTr("Nothing matches \"%1\". Try a different word.").arg(root.filterText.trim())
                color: root.theme.textSecondary
                font.pixelSize: 12
                wrapMode: Text.Wrap
                horizontalAlignment: Text.AlignHCenter
            }

            Item { Layout.fillHeight: true }
        }

        // ── Footer ──
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 1
            color: root.theme.borderSubtle
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: 20
            Layout.rightMargin: 16
            Layout.topMargin: 12
            Layout.bottomMargin: 14
            spacing: 8

            Label {
                Layout.fillWidth: true
                text: root.addedThisSession === 0
                      ? qsTr("Tap a song to add it")
                      : (root.addedThisSession === 1 ? qsTr("1 song added") : qsTr("%1 songs added").arg(root.addedThisSession))
                color: root.addedThisSession > 0 ? root.theme.textAccent : root.theme.textMuted
                font.pixelSize: 12
                font.weight: root.addedThisSession > 0 ? Font.DemiBold : Font.Normal
                elide: Text.ElideRight
                Behavior on color { ColorAnimation { duration: 160 } }
            }

            IconButton {
                theme: root.theme
                primary: true
                size: 36
                iconSize: 14
                icon: "check"
                text: qsTr("Done")
                onClicked: root.close()
            }
        }
    }
}
