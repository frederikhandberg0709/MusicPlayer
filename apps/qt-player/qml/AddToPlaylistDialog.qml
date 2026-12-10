import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtQuick.Layouts
import Music.Player

// "Add to playlist" sheet: a frosted card over a blurred, dimmed copy of the window.
// Playlists that already hold the track show an "Added" chip; picking one of those asks
// inline before adding a second copy instead of silently duplicating the song.
Popup {
    id: root

    required property var theme
    required property var player
    property var playlists: []

    // Items captured for the blurred backdrop (the window background and its content item).
    property Item backdropItem: null
    property Item contentSourceItem: null

    property string trackId: ""
    property string trackTitle: ""
    property string trackArtist: ""
    property string artworkUrl: ""

    // { "<playlist id>": count } for playlists that already contain the track
    property var trackCounts: ({})
    // Playlist whose row is showing the "add again?" confirmation
    property string confirmPlaylistId: ""
    // Playlist the track was just added to (row shows a check, then the sheet closes)
    property string justAddedId: ""

    readonly property bool busy: justAddedId.length > 0

    function refreshCounts() {
        if (trackId.length === 0) {
            trackCounts = ({})
            return
        }
        try {
            trackCounts = JSON.parse(player.playlistTrackCountsJson(trackId))
        } catch (err) {
            trackCounts = ({})
        }
    }

    function countIn(playlistId) {
        var n = trackCounts[playlistId]
        return n === undefined ? 0 : n
    }

    function formatDuration(secs) {
        var mins = Math.round(secs / 60)
        if (mins < 60)
            return qsTr("%1 min").arg(mins)
        var h = Math.floor(mins / 60)
        var m = mins % 60
        return m === 0 ? qsTr("%1 h").arg(h) : qsTr("%1 h %2 min").arg(h).arg(m)
    }

    function addTo(playlistId) {
        if (busy || playlistId.length === 0)
            return
        if (player.addTrackToPlaylist(playlistId, trackId)) {
            confirmPlaylistId = ""
            justAddedId = playlistId
            refreshCounts()
            closeTimer.restart()
        }
    }

    function requestAdd(playlistId) {
        if (busy)
            return
        if (countIn(playlistId) > 0)
            confirmPlaylistId = confirmPlaylistId === playlistId ? "" : playlistId
        else
            addTo(playlistId)
    }

    function createAndAdd() {
        var name = newNameField.text.trim()
        if (busy || name.length === 0)
            return
        var newId = player.createPlaylist(name)
        if (newId && newId.length > 0) {
            newNameField.text = ""
            addTo(newId)
        }
    }

    onPlaylistsChanged: if (opened || visible) refreshCounts()

    onAboutToShow: {
        confirmPlaylistId = ""
        justAddedId = ""
        newNameField.text = ""
        refreshCounts()
        playlistList.positionViewAtBeginning()
    }
    onClosed: {
        closeTimer.stop()
        justAddedId = ""
        confirmPlaylistId = ""
    }

    Timer {
        id: closeTimer
        interval: 650
        onTriggered: root.close()
    }

    parent: Overlay.overlay
    anchors.centerIn: Overlay.overlay
    modal: true
    focus: true
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
    width: Math.min((parent ? parent.width : 460) - 32, 440)
    // Hug the content; long lists scroll once the card reaches its maximum height.
    height: Math.min((parent ? parent.height : 560) - 48, 560, contentItem.implicitHeight)
    padding: 0

    // ── Backdrop: the live window, blurred and dimmed ──
    Overlay.modal: Item {
        // Popup drives the dimmer's opacity 0 <-> 1 through QML, so this fades it.
        Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

        Item {
            id: snapshot
            anchors.fill: parent
            visible: false

            Rectangle {
                anchors.fill: parent
                color: root.theme.bgWindow
            }
            ShaderEffectSource {
                anchors.fill: parent
                sourceItem: root.visible ? root.backdropItem : null
                live: root.visible
                // Half resolution: the blur hides the detail and this keeps it cheap.
                textureSize: Qt.size(Math.max(1, width / 2), Math.max(1, height / 2))
            }
            ShaderEffectSource {
                x: root.contentSourceItem ? root.contentSourceItem.x : 0
                y: root.contentSourceItem ? root.contentSourceItem.y : 0
                width: root.contentSourceItem ? root.contentSourceItem.width : 0
                height: root.contentSourceItem ? root.contentSourceItem.height : 0
                sourceItem: root.visible ? root.contentSourceItem : null
                live: root.visible
                textureSize: Qt.size(Math.max(1, width / 2), Math.max(1, height / 2))
            }
        }

        MultiEffect {
            anchors.fill: parent
            source: snapshot
            autoPaddingEnabled: false
            blurEnabled: true
            blur: 1.0
            blurMax: 48
            blurMultiplier: 0.8
            saturation: 0.15
        }

        Rectangle {
            anchors.fill: parent
            color: root.theme.modalScrim
        }
    }

    enter: Transition {
        ParallelAnimation {
            NumberAnimation { property: "opacity"; from: 0.0; to: 1.0; duration: 180; easing.type: Easing.OutCubic }
            NumberAnimation { property: "scale"; from: 0.94; to: 1.0; duration: 260; easing.type: Easing.OutBack; easing.overshoot: 1.2 }
        }
    }
    exit: Transition {
        ParallelAnimation {
            NumberAnimation { property: "opacity"; from: 1.0; to: 0.0; duration: 140; easing.type: Easing.InCubic }
            NumberAnimation { property: "scale"; from: 1.0; to: 0.97; duration: 140; easing.type: Easing.InCubic }
        }
    }

    background: Item {
        // Soft drop shadow under the card. Analytic (no texture), so it follows the card as the
        // popup grows; a MultiEffect over a hidden source kept its first size and left the
        // bottom of a taller card unpainted.
        RectangularShadow {
            anchors.fill: parent
            radius: 20
            offset.y: 14
            blur: 48
            color: root.theme.modalShadow
        }
        Rectangle {
            anchors.fill: parent
            radius: 20
            color: root.theme.bgModal
        }
        // Faint accent glow along the top edge, tinted by the playing cover
        Rectangle {
            anchors.fill: parent
            radius: 20
            gradient: Gradient {
                GradientStop { position: 0.0; color: root.theme.withAlpha(root.theme.accent, root.theme.isLight ? 0.07 : 0.12) }
                GradientStop { position: 0.35; color: "transparent" }
            }
        }
        Rectangle {
            anchors.fill: parent
            radius: 20
            color: "transparent"
            border.width: 1
            border.color: root.theme.borderGlass
        }
    }

    contentItem: ColumnLayout {
        spacing: 0
        Accessible.role: Accessible.Dialog
        Accessible.name: qsTr("Add \"%1\" to a playlist").arg(root.trackTitle)

        // ── Header: what is being added ──
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: 20
            Layout.rightMargin: 12
            Layout.topMargin: 20
            spacing: 14

            ArtworkImage {
                theme: root.theme
                source: root.artworkUrl
                radius: root.theme.radiusMd
                sourceSize: 128
                Layout.preferredWidth: 52
                Layout.preferredHeight: 52
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 2

                Label {
                    text: qsTr("ADD TO PLAYLIST")
                    color: root.theme.textMuted
                    font.pixelSize: 10
                    font.weight: Font.DemiBold
                    font.letterSpacing: 1.2
                }
                Label {
                    Layout.fillWidth: true
                    text: root.trackTitle
                    color: root.theme.textPrimary
                    font.pixelSize: 16
                    font.weight: Font.DemiBold
                    elide: Text.ElideRight
                }
                Label {
                    Layout.fillWidth: true
                    visible: root.trackArtist.length > 0
                    text: root.trackArtist
                    color: root.theme.textSecondary
                    font.pixelSize: 12
                    elide: Text.ElideRight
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

        // ── Create a new playlist ──
        Rectangle {
            id: createBox
            Layout.fillWidth: true
            Layout.leftMargin: 16
            Layout.rightMargin: 16
            Layout.topMargin: 18
            Layout.preferredHeight: 46
            radius: 23
            color: root.theme.bgChip
            border.width: 1
            border.color: newNameField.activeFocus ? root.theme.borderAccent : root.theme.borderGlass
            Behavior on border.color { ColorAnimation { duration: 120 } }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 16
                anchors.rightMargin: 6
                spacing: 8

                Glyph {
                    name: "plus"
                    color: newNameField.activeFocus ? root.theme.textAccent : root.theme.textMuted
                    Layout.preferredWidth: 16
                    Layout.preferredHeight: 16
                }

                TextField {
                    id: newNameField
                    Layout.fillWidth: true
                    placeholderText: qsTr("New playlist name")
                    placeholderTextColor: root.theme.textMuted
                    color: root.theme.textPrimary
                    selectionColor: root.theme.withAlpha(root.theme.accent, 0.45)
                    selectedTextColor: root.theme.textPrimary
                    font.pixelSize: 13
                    background: null
                    leftPadding: 0
                    rightPadding: 0
                    Accessible.role: Accessible.EditableText
                    Accessible.name: qsTr("New playlist name")
                    onAccepted: root.createAndAdd()
                }

                IconButton {
                    theme: root.theme
                    primary: true
                    size: 34
                    iconSize: 14
                    icon: "plus"
                    text: qsTr("Create")
                    tooltip: qsTr("Create playlist and add this song")
                    enabled: newNameField.text.trim().length > 0 && !root.busy
                    onClicked: root.createAndAdd()
                }
            }
        }

        // ── Section label ──
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: 20
            Layout.rightMargin: 20
            Layout.topMargin: 20
            Layout.bottomMargin: 6
            visible: root.playlists.length > 0

            Label {
                text: qsTr("YOUR PLAYLISTS")
                color: root.theme.textMuted
                font.pixelSize: 10
                font.weight: Font.DemiBold
                font.letterSpacing: 1.2
            }
            Item { Layout.fillWidth: true }
            Label {
                text: root.playlists.length
                color: root.theme.textMuted
                font.pixelSize: 11
                font.features: { "tnum": 1 }
            }
        }

        // ── Playlist list ──
        ListView {
            id: playlistList
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.preferredHeight: contentHeight + topMargin + bottomMargin
            Layout.bottomMargin: 10
            visible: root.playlists.length > 0
            clip: true
            spacing: 2
            leftMargin: 10
            rightMargin: 10
            bottomMargin: 4
            model: root.playlists
            boundsBehavior: Flickable.StopAtBounds
            keyNavigationEnabled: true
            Component.onCompleted: ScrollPhysics.installOverscrollFilter(playlistList)
            ScrollBar.vertical: OverlayScrollBar {
                policy: playlistList.contentHeight + playlistList.topMargin + playlistList.bottomMargin > playlistList.height + 0.5
                    ? ScrollBar.AsNeeded
                    : ScrollBar.AlwaysOff
            }
            Accessible.role: Accessible.List
            Accessible.name: qsTr("Playlists")

            delegate: Item {
                id: row

                required property var modelData
                required property int index

                readonly property int count: root.countIn(modelData.id)
                readonly property bool contains: count > 0
                readonly property bool confirming: root.confirmPlaylistId === modelData.id
                readonly property bool justAdded: root.justAddedId === modelData.id
                readonly property bool hovered: rowMouse.containsMouse

                width: ListView.view.width - ListView.view.leftMargin - ListView.view.rightMargin
                height: 60 + (confirming ? confirmPanel.implicitHeight + 8 : 0)
                clip: true
                Behavior on height { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }

                activeFocusOnTab: true
                Accessible.role: Accessible.Button
                Accessible.name: contains
                    ? qsTr("%1, already contains this song").arg(modelData.name)
                    : qsTr("Add to %1").arg(modelData.name)
                Accessible.onPressAction: root.requestAdd(modelData.id)
                Keys.onReturnPressed: root.requestAdd(modelData.id)
                Keys.onSpacePressed: root.requestAdd(modelData.id)

                Rectangle {
                    anchors.fill: parent
                    radius: root.theme.radiusMd
                    color: row.justAdded ? root.theme.navSelected
                         : (row.confirming ? root.theme.bgChip
                         : (rowMouse.pressed ? root.theme.bgPressed
                         : (row.hovered ? root.theme.bgHover : "transparent")))
                    border.width: row.activeFocus ? 2 : (row.confirming ? 1 : 0)
                    border.color: row.activeFocus ? root.theme.focusRing : root.theme.borderGlass
                    Behavior on color { ColorAnimation { duration: 120 } }
                }

                MouseArea {
                    id: rowMouse
                    x: 0
                    y: 0
                    width: parent.width
                    height: 60
                    hoverEnabled: true
                    cursorShape: root.busy ? Qt.ArrowCursor : Qt.PointingHandCursor
                    onClicked: root.requestAdd(row.modelData.id)
                }

                RowLayout {
                    x: 10
                    width: parent.width - 22
                    height: 60
                    spacing: 12

                    // Playlist tile
                    Rectangle {
                        Layout.preferredWidth: 40
                        Layout.preferredHeight: 40
                        radius: 8
                        gradient: Gradient {
                            orientation: Gradient.Vertical
                            GradientStop { position: 0.0; color: root.theme.withAlpha(root.theme.accent, root.theme.isLight ? 0.18 : 0.28) }
                            GradientStop { position: 1.0; color: root.theme.withAlpha(root.theme.accentAlt, root.theme.isLight ? 0.12 : 0.20) }
                        }

                        Glyph {
                            anchors.centerIn: parent
                            width: 18
                            height: 18
                            name: "playlists"
                            color: root.theme.textAccent
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2

                        Label {
                            Layout.fillWidth: true
                            text: row.modelData.name
                            color: root.theme.textPrimary
                            font.pixelSize: 13
                            font.weight: Font.DemiBold
                            elide: Text.ElideRight
                        }
                        Label {
                            Layout.fillWidth: true
                            text: row.modelData.trackCount === 1
                                  ? qsTr("1 song · %1").arg(root.formatDuration(row.modelData.totalDurationSecs))
                                  : qsTr("%1 songs · %2").arg(row.modelData.trackCount).arg(root.formatDuration(row.modelData.totalDurationSecs))
                            color: root.theme.textSecondary
                            font.pixelSize: 12
                            elide: Text.ElideRight
                        }
                    }

                    // State on the right: "Added" chip, or a plus that appears on hover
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

                        // Little pop when the song lands in this playlist
                        SequentialAnimation on scale {
                            running: row.justAdded
                            NumberAnimation { from: 0.6; to: 1.0; duration: 320; easing.type: Easing.OutBack; easing.overshoot: 2.2 }
                        }
                    }

                    Rectangle {
                        visible: !row.contains
                        Layout.preferredWidth: 28
                        Layout.preferredHeight: 28
                        radius: 14
                        color: root.theme.bgChip
                        border.width: 1
                        border.color: root.theme.borderGlass
                        opacity: row.hovered || row.activeFocus ? 1.0 : 0.0
                        Behavior on opacity { NumberAnimation { duration: 120 } }

                        Glyph {
                            anchors.centerIn: parent
                            width: 14
                            height: 14
                            name: "plus"
                            color: root.theme.textPrimary
                        }
                    }
                }

                // Inline "already in this playlist" confirmation
                ColumnLayout {
                    id: confirmPanel
                    x: 12
                    y: 60
                    width: parent.width - 24
                    spacing: 10
                    opacity: row.confirming ? 1.0 : 0.0
                    Behavior on opacity { NumberAnimation { duration: 180 } }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 8

                        Glyph {
                            Layout.preferredWidth: 15
                            Layout.preferredHeight: 15
                            Layout.alignment: Qt.AlignTop
                            Layout.topMargin: 1
                            name: "alert"
                            color: root.theme.warningText
                        }
                        Label {
                            Layout.fillWidth: true
                            text: row.count > 1
                                  ? qsTr("This song is already in \"%1\" %2 times. Add another copy?").arg(row.modelData.name).arg(row.count)
                                  : qsTr("This song is already in \"%1\". Add it again?").arg(row.modelData.name)
                            color: root.theme.textSecondary
                            font.pixelSize: 12
                            wrapMode: Text.Wrap
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        Layout.bottomMargin: 2
                        spacing: 8

                        Item { Layout.fillWidth: true }

                        IconButton {
                            theme: root.theme
                            tonal: true
                            size: 32
                            text: qsTr("Cancel")
                            enabled: row.confirming
                            onClicked: root.confirmPlaylistId = ""
                        }
                        IconButton {
                            theme: root.theme
                            primary: true
                            size: 32
                            iconSize: 13
                            icon: "plus"
                            text: qsTr("Add Again")
                            enabled: row.confirming && !root.busy
                            onClicked: root.addTo(row.modelData.id)
                        }
                    }
                }
            }
        }

        // ── Empty state ──
        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.preferredHeight: 220
            visible: root.playlists.length === 0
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
                    name: "playlists"
                    color: root.theme.textAccent
                }
            }
            Label {
                Layout.alignment: Qt.AlignHCenter
                text: qsTr("No playlists yet")
                color: root.theme.textPrimary
                font.pixelSize: 14
                font.weight: Font.DemiBold
            }
            Label {
                Layout.alignment: Qt.AlignHCenter
                Layout.maximumWidth: 260
                text: qsTr("Name one above and this song will be its first track.")
                color: root.theme.textSecondary
                font.pixelSize: 12
                wrapMode: Text.Wrap
                horizontalAlignment: Text.AlignHCenter
            }

            Item { Layout.fillHeight: true }
        }
    }
}
