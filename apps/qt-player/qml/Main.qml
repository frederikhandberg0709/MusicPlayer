import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import Music.Player

ApplicationWindow {
    id: window
    width: 1080
    height: 720
    minimumWidth: 360
    minimumHeight: 560
    visible: true
    title: player.hasTrack ? qsTr("%1 — MusicPlayer").arg(player.currentTitle) : qsTr("MusicPlayer")
    color: "#111216"

    readonly property bool isCompact: width < 700
    property int activeTab: 0
    property real lastNonZeroVolume: 1.0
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

    PlayerController {
        id: player
    }

    Component.onCompleted: {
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

    Shortcut {
        sequence: "Space"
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
                Layout.preferredWidth: 220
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
                        Layout.bottomMargin: 8
                    }

                    Button {
                        Layout.fillWidth: true
                        text: qsTr("Open Audio File...")
                        highlighted: true
                        onClicked: fileDialog.open()
                    }

                    Item { Layout.preferredHeight: 4 }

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
                    anchors.margins: 24
                    spacing: 16

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 12

                        Label {
                            text: window.navItems[window.activeTab].label
                            color: "#F9FAFB"
                            font.pixelSize: 24
                            font.weight: Font.DemiBold
                            Layout.fillWidth: true
                        }

                        Button {
                            visible: window.isCompact || window.activeTab === 0
                            text: qsTr("Open File...")
                            highlighted: true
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

                    // Active Track Card / Empty Drop Zone on Library tab
                    Rectangle {
                        visible: window.activeTab === 0
                        Layout.fillWidth: true
                        implicitHeight: trackCardCol.implicitHeight + 36
                        radius: 12
                        color: "#171920"
                        border.color: "#262A36"
                        border.width: 1

                        ColumnLayout {
                            id: trackCardCol
                            anchors.fill: parent
                            anchors.margins: 18
                            spacing: 8

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 10

                                Label {
                                    text: player.hasTrack ? player.currentTitle : qsTr("Ready for local playback")
                                    color: "#F9FAFB"
                                    font.pixelSize: 18
                                    font.weight: Font.DemiBold
                                    elide: Text.ElideRight
                                    Layout.fillWidth: true
                                }

                                Rectangle {
                                    visible: player.hasTrack
                                    radius: 6
                                    color: player.playing ? "#1E3A2F" : "#252936"
                                    implicitWidth: stateLabel.implicitWidth + 16
                                    implicitHeight: stateLabel.implicitHeight + 8

                                    Label {
                                        id: stateLabel
                                        anchors.centerIn: parent
                                        text: player.playbackState
                                        color: player.playing ? "#6EE7B7" : "#D1D5DB"
                                        font.pixelSize: 12
                                        font.weight: Font.Medium
                                    }
                                }
                            }

                            Label {
                                text: player.hasTrack
                                      ? (player.currentAlbum.length > 0
                                         ? qsTr("%1 — %2").arg(player.currentArtist).arg(player.currentAlbum)
                                         : player.currentArtist)
                                      : qsTr("Open an MP3, FLAC, WAV, OGG, AAC/M4A, or OPUS file (or drag and drop it onto this window) to test native Rust playback, seeking, volume, and speed control.")
                                color: "#9CA3AF"
                                font.pixelSize: 14
                                wrapMode: Text.Wrap
                                Layout.fillWidth: true
                            }

                            Label {
                                visible: player.hasTrack
                                text: window.formatAudioSpec(player.currentFormat, player.sampleRate, player.channels)
                                color: "#60A5FA"
                                font.pixelSize: 12
                                font.weight: Font.Medium
                            }

                            Label {
                                visible: player.hasTrack && player.currentFilePath.length > 0
                                text: player.currentFilePath
                                color: "#6B7280"
                                font.pixelSize: 11
                                elide: Text.ElideMiddle
                                Layout.fillWidth: true
                            }
                        }
                    }

                    Label {
                        visible: window.activeTab === 1 || window.activeTab === 2
                        text: qsTr("Offline local music library powered by Rust + Qt Quick (CXX-Qt). Interactive playlists and instant search arrive in Milestones 2–3.")
                        color: "#9CA3AF"
                        wrapMode: Text.Wrap
                        Layout.fillWidth: true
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

                    Item { Layout.fillHeight: true }
                }
            }
        }

        // Now Playing bar with scrubber, transport controls, speed, and volume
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
                                  ? qsTr("%1 • %2").arg(player.currentArtist).arg(player.currentFormat)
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
                        onClicked: player.cycleShuffleMode()
                    }

                    Button {
                        text: qsTr("Stop")
                        enabled: player.hasTrack && player.playbackState !== "Stopped"
                        onClicked: player.stop()
                    }

                    Button {
                        text: player.playing ? qsTr("Pause") : qsTr("Play")
                        highlighted: true
                        enabled: player.hasTrack
                        onClicked: player.togglePlayback()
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
}
