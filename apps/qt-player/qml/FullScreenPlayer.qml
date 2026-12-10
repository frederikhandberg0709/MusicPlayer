import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: root

    required property var player
    required property var theme
    required property var waveformPeaks
    required property var formatTimeFn
    required property var formatAudioSpecFn
    required property var cycleSpeedFn
    property bool open: false
    property real lastNonZeroVolume: 1.0

    signal closeRequested()
    signal openQueueRequested()
    signal openEqualizerRequested()

    property real dragDismissY: 0.0

    color: root.theme.bgOverlay
    visible: open || y < parent.height - 1
    y: open ? dragDismissY : (parent ? parent.height : 1000)
    z: 50

    Behavior on y {
        enabled: !dismissDragArea.pressed
        NumberAnimation {
            duration: 240
            easing.type: Easing.OutCubic
        }
    }

    Accessible.role: Accessible.Dialog
    Accessible.name: qsTr("Full-screen Now Playing player")

    // Capture background clicks so underlying list doesn't receive stray taps
    MouseArea {
        anchors.fill: parent
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.leftMargin: 20
        anchors.rightMargin: 20
        anchors.topMargin: 12
        anchors.bottomMargin: 20
        spacing: 14

        // Pull-down drag handle + header bar
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: 52

            MouseArea {
                id: dismissDragArea
                anchors.fill: parent
                property real startY: 0
                onPressed: function(mouse) {
                    startY = mouse.y
                    root.dragDismissY = 0
                }
                onPositionChanged: function(mouse) {
                    if (pressed) {
                        root.dragDismissY = Math.max(0, mouse.y - startY)
                    }
                }
                onReleased: {
                    if (root.dragDismissY > 90) {
                        root.dragDismissY = 0
                        root.closeRequested()
                    } else {
                        root.dragDismissY = 0
                    }
                }
                onCanceled: root.dragDismissY = 0
            }

            ColumnLayout {
                anchors.fill: parent
                spacing: 4

                Rectangle {
                    Layout.alignment: Qt.AlignHCenter
                    width: 44
                    height: 4
                    radius: 2
                    color: root.theme.borderStrong
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    ToolButton {
                        text: "▼"
                        implicitWidth: 42
                        implicitHeight: 42
                        PillToolTip {
                            theme: root.theme
                            hovered: parent.hovered
                            pressed: parent.pressed
                            text: qsTr("Minimize Player")
                            shortcut: "Escape"
                        }
                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("Close full-screen player")
                        onClicked: root.closeRequested()
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 1

                        Label {
                            Layout.fillWidth: true
                            horizontalAlignment: Text.AlignHCenter
                            text: qsTr("Now Playing")
                            color: root.theme.textPrimary
                            font.pixelSize: 14
                            font.weight: Font.DemiBold
                        }

                        Label {
                            Layout.fillWidth: true
                            horizontalAlignment: Text.AlignHCenter
                            text: player.hasTrack
                                ? root.formatAudioSpecFn(player.currentFormat, player.sampleRate, player.channels)
                                : qsTr("Offline Audio Engine")
                            color: root.theme.textSecondary
                            font.pixelSize: 11
                            elide: Text.ElideRight
                        }
                    }

                    ToolButton {
                        text: root.theme.isLight ? "☀" : (root.theme.isOled ? "●" : "☾")
                        implicitWidth: 42
                        implicitHeight: 42
                        PillToolTip {
                            theme: root.theme
                            hovered: parent.hovered
                            pressed: parent.pressed
                            text: qsTr("Theme: %1 (Click to switch)").arg(player.themeDisplayName)
                        }
                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("Switch theme, currently %1").arg(player.themeDisplayName)
                        onClicked: player.cycleThemeMode()
                    }
                }
            }
        }

        // Large Album Artwork
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.minimumHeight: 160

            readonly property real artSize: Math.min(width - 16, height - 8, 340)

            Rectangle {
                anchors.centerIn: parent
                width: parent.artSize
                height: parent.artSize
                radius: 16
                color: root.theme.bgArtwork
                border.color: root.theme.borderSubtle
                border.width: 1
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
                    text: "♫"
                    color: root.theme.textMuted
                    font.pixelSize: Math.max(48, parent.width * 0.28)
                    Accessible.ignored: true
                }
            }
        }

        // Track Title, Artist & Album
        ColumnLayout {
            Layout.fillWidth: true
            Layout.maximumWidth: 560
            Layout.alignment: Qt.AlignHCenter
            spacing: 4

            Label {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                text: player.currentTitle
                color: root.theme.textPrimary
                font.pixelSize: 22
                font.weight: Font.Bold
                elide: Text.ElideRight
            }

            Label {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                text: player.currentAlbum.length > 0
                    ? qsTr("%1 — %2").arg(player.currentArtist).arg(player.currentAlbum)
                    : player.currentArtist
                color: root.theme.textSecondary
                font.pixelSize: 14
                elide: Text.ElideRight
            }
        }

        // Waveform progress scrubber with timestamps
        ColumnLayout {
            Layout.fillWidth: true
            Layout.maximumWidth: 560
            Layout.alignment: Qt.AlignHCenter
            spacing: 6

            WaveformScrubber {
                id: fullScrubber
                Layout.fillWidth: true
                Layout.preferredHeight: 52
                theme: root.theme
                peaks: root.waveformPeaks
                positionSecs: player.positionSecs
                durationSecs: player.durationSecs
                interactive: player.hasTrack
                loading: player.waveformLoading
                compact: true
                formatTimeFn: root.formatTimeFn
                onSeekRequested: function(targetSecs) {
                    player.seekTo(targetSecs)
                }
            }

            RowLayout {
                Layout.fillWidth: true

                Label {
                    text: root.formatTimeFn(fullScrubber.displaySecs)
                    color: root.theme.textSecondary
                    font.pixelSize: 12
                    font.family: "monospace"
                }

                Item { Layout.fillWidth: true }

                Label {
                    visible: player.waveformLoading && player.hasTrack
                    text: qsTr("Analyzing waveform...")
                    color: root.theme.textMuted
                    font.pixelSize: 11
                }

                Item { Layout.fillWidth: true }

                Label {
                    text: root.formatTimeFn(player.durationSecs)
                    color: root.theme.textSecondary
                    font.pixelSize: 12
                    font.family: "monospace"
                }
            }
        }

        // Primary touch-friendly transport controls
        RowLayout {
            Layout.alignment: Qt.AlignHCenter
            spacing: 12

            Button {
                implicitWidth: 50
                implicitHeight: 44
                text: player.shuffleMode === "Smart" ? "⇄★" : "⇄"
                highlighted: player.shuffleMode !== "Off"
                PillToolTip {
                    theme: root.theme
                    hovered: parent.hovered
                    pressed: parent.pressed
                    text: qsTr("Shuffle: %1").arg(player.shuffleMode)
                }
                Accessible.role: Accessible.Button
                Accessible.name: qsTr("Shuffle mode, currently %1").arg(player.shuffleMode)
                onClicked: player.cycleShuffleMode()
            }

            Button {
                implicitWidth: 52
                implicitHeight: 48
                text: "⏮"
                font.pixelSize: 18
                enabled: player.canGoPrevious || player.hasTrack
                Accessible.role: Accessible.Button
                Accessible.name: qsTr("Previous track")
                onClicked: player.previousTrack()
            }

            Button {
                implicitWidth: 68
                implicitHeight: 58
                text: player.playing ? "❚❚" : "▶"
                font.pixelSize: 22
                highlighted: true
                enabled: player.hasTrack
                Accessible.role: Accessible.Button
                Accessible.name: player.playing ? qsTr("Pause") : qsTr("Play")
                onClicked: player.togglePlayback()
            }

            Button {
                implicitWidth: 52
                implicitHeight: 48
                text: "⏭"
                font.pixelSize: 18
                enabled: player.canGoNext
                Accessible.role: Accessible.Button
                Accessible.name: qsTr("Next track")
                onClicked: player.nextTrack()
            }

            Button {
                implicitWidth: 50
                implicitHeight: 44
                text: player.repeatMode === "One" ? "↻1" : "↻"
                highlighted: player.repeatMode !== "Off"
                PillToolTip {
                    theme: root.theme
                    hovered: parent.hovered
                    pressed: parent.pressed
                    text: qsTr("Repeat: %1").arg(player.repeatMode)
                }
                Accessible.role: Accessible.Button
                Accessible.name: qsTr("Repeat mode, currently %1").arg(player.repeatMode)
                onClicked: player.cycleRepeatMode()
            }
        }

        // Volume slider
        RowLayout {
            Layout.fillWidth: true
            Layout.maximumWidth: 560
            Layout.alignment: Qt.AlignHCenter
            spacing: 8

            ToolButton {
                text: player.volume <= 0.001 ? qsTr("Muted") : qsTr("Vol")
                implicitHeight: 36
                Accessible.role: Accessible.Button
                Accessible.name: player.volume <= 0.001 ? qsTr("Unmute audio") : qsTr("Mute audio")
                onClicked: {
                    if (player.volume > 0.001) {
                        root.lastNonZeroVolume = player.volume
                        player.applyVolume(0.0)
                    } else {
                        player.applyVolume(root.lastNonZeroVolume > 0.05 ? root.lastNonZeroVolume : 1.0)
                    }
                }
            }

            Slider {
                id: fullVolSlider
                Layout.fillWidth: true
                from: 0.0
                to: 1.0
                value: player.volume
                Accessible.role: Accessible.Slider
                Accessible.name: qsTr("Volume, %1 percent").arg(Math.round(value * 100))

                Connections {
                    target: root.player
                    function onVolumeChanged() {
                        if (!fullVolSlider.pressed) {
                            fullVolSlider.value = player.volume
                        }
                    }
                }

                onMoved: {
                    if (value > 0.001) {
                        root.lastNonZeroVolume = value
                    }
                    player.applyVolume(value)
                }
            }

            Label {
                Layout.preferredWidth: 38
                text: Math.round(player.volume * 100) + "%"
                color: root.theme.textSecondary
                font.pixelSize: 12
                font.family: "monospace"
                horizontalAlignment: Text.AlignRight
            }
        }

        // Secondary quick actions (Speed, EQ, Queue)
        RowLayout {
            Layout.fillWidth: true
            Layout.maximumWidth: 560
            Layout.alignment: Qt.AlignHCenter
            spacing: 10

            Button {
                Layout.fillWidth: true
                implicitHeight: 40
                text: qsTr("Speed: %1x").arg(player.playbackSpeed.toFixed(2).replace(/\.?0+$/, ""))
                Accessible.role: Accessible.Button
                Accessible.name: qsTr("Cycle playback speed, currently %1 times").arg(player.playbackSpeed)
                onClicked: root.cycleSpeedFn()
            }

            Button {
                Layout.fillWidth: true
                implicitHeight: 40
                text: player.eqBypassed ? qsTr("EQ: Off") : qsTr("EQ: %1").arg(player.activeEqPreset)
                Accessible.role: Accessible.Button
                Accessible.name: qsTr("Open 10-band equalizer")
                onClicked: {
                    root.closeRequested()
                    root.openEqualizerRequested()
                }
            }

            Button {
                Layout.fillWidth: true
                implicitHeight: 40
                text: player.queueCount > 0 ? qsTr("Queue (%1)").arg(player.queueCount) : qsTr("Queue")
                Accessible.role: Accessible.Button
                Accessible.name: qsTr("Open playback queue")
                onClicked: {
                    root.closeRequested()
                    root.openQueueRequested()
                }
            }
        }
    }
}
