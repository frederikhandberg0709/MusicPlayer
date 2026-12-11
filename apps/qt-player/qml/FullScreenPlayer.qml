import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtQuick.Layouts

// Full-screen Now Playing. The cover is the hero: it glows in its own colors over a
// full-bleed blur of itself. Art and controls sit side by side on wide windows and
// stack on narrow (mobile) ones.
Rectangle {
    id: root

    required property var player
    required property var theme
    required property var waveformPeaks
    required property var formatTimeFn
    required property var formatAudioSpecFn
    required property var speedOptions
    property bool open: false

    // User effect settings, 0 (off) .. 1. 0.6 is the default look.
    property real blurStrength: 0.6
    property real glowStrength: 0.6
    readonly property real glowGain: glowStrength / 0.6

    signal closeRequested()
    signal openQueueRequested()
    signal openEqualizerRequested()
    signal muteToggled()
    signal volumeMoved(real value)

    property real dragDismissY: 0.0
    // While closed: how far the mini player's swipe-up has pulled this up from the bottom edge.
    property real pullUpDistance: 0.0

    readonly property bool wide: width >= 820 && width > height * 1.15
    readonly property string artUrl: player.currentArtworkUrl || ""

    color: root.theme.bgWindow
    clip: true
    // 0 = fully open, 1 = tucked below the window. Animating this (rather than `y`) keeps the
    // player from sliding down across the window at startup while the window gets its size.
    property real slide: open ? 0.0 : 1.0
    Behavior on slide { NumberAnimation { duration: 240; easing.type: Easing.OutCubic } }
    Behavior on dragDismissY {
        enabled: !dismissDragArea.pressed
        NumberAnimation { duration: 240; easing.type: Easing.OutCubic }
    }

    visible: open || slide < 0.999 || pullUpDistance > 0.5
    // The min() lets the open slide take over from a pull-up without a jump.
    y: dragDismissY + Math.min(slide * (parent ? parent.height : 1000),
                               (parent ? parent.height : 1000) - pullUpDistance)
    z: 50

    Accessible.role: Accessible.Dialog
    Accessible.name: qsTr("Full-screen Now Playing player")

    // ── Backdrop: the cover, blown up and blurred across the whole screen ──
    Item {
        id: backdropSource
        anchors.fill: parent
        visible: false

        CrossfadeImage {
            id: backdropImage
            anchors.fill: parent
            source: root.artUrl
            // Tiny source: the blur makes detail irrelevant and keeps this cheap.
            sourceSize: 64
            duration: 900
        }

        // Accent wash when there is no artwork. Opacity, never `visible`, inside an effect source.
        Rectangle {
            anchors.fill: parent
            opacity: backdropImage.hasImage ? 0.0 : 1.0
            Behavior on opacity { NumberAnimation { duration: 700; easing.type: Easing.OutCubic } }
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: root.theme.accent }
                GradientStop { position: 1.0; color: root.theme.accentAlt }
            }
        }
    }

    MultiEffect {
        anchors.fill: parent
        source: backdropSource
        visible: root.blurStrength > 0.001
        blurEnabled: true
        blur: 1.0
        blurMax: 64
        blurMultiplier: 1.5 + root.blurStrength
        saturation: 0.35
        opacity: Math.min(1.0, root.theme.backdropOpacity * 1.5 * (root.blurStrength / 0.6)
                          * (backdropImage.hasImage ? (root.player.playing ? 1.0 : 0.8) : 0.55))
        Behavior on opacity { NumberAnimation { duration: 700; easing.type: Easing.OutCubic } }
    }

    // Legibility scrim: settles back into the window color where the text and controls sit.
    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            orientation: root.wide ? Gradient.Horizontal : Gradient.Vertical
            GradientStop { position: 0.0; color: root.theme.withAlpha(root.theme.bgWindow, 0.10) }
            GradientStop { position: 0.45; color: root.theme.withAlpha(root.theme.bgWindow, 0.30) }
            GradientStop { position: 1.0; color: root.theme.withAlpha(root.theme.bgWindow, 0.72) }
        }
    }

    // Capture background clicks so the list underneath doesn't receive stray taps
    MouseArea {
        anchors.fill: parent
    }

    // ── Header: minimize · audio format · theme ──
    Item {
        id: header
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.leftMargin: 16
        anchors.rightMargin: 16
        anchors.topMargin: 6
        height: 58

        // Pull-down to dismiss
        MouseArea {
            id: dismissDragArea
            anchors.fill: parent
            hoverEnabled: true
            property real startY: 0
            onPressed: function(mouse) {
                startY = mouse.y
                root.dragDismissY = 0
            }
            onPositionChanged: function(mouse) {
                if (pressed)
                    root.dragDismissY = Math.max(0, mouse.y - startY)
            }
            onReleased: {
                var dismiss = root.dragDismissY > 90
                root.dragDismissY = 0
                if (dismiss)
                    root.closeRequested()
            }
            onCanceled: root.dragDismissY = 0
        }

        Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            width: dismissDragArea.pressed ? 48 : 36
            height: 4
            radius: 2
            color: root.theme.textMuted
            opacity: dismissDragArea.pressed ? 0.9 : (dismissDragArea.containsMouse ? 0.6 : 0.35)
            Behavior on width { NumberAnimation { duration: 160; easing.type: Easing.OutBack } }
            Behavior on opacity { NumberAnimation { duration: 120 } }
        }

        IconButton {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: 4
            theme: root.theme
            size: 40
            iconSize: 20
            icon: "chevron-down"
            tooltip: qsTr("Minimize player")
            tooltipShortcut: "Escape"
            onClicked: root.closeRequested()
        }

        Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: 4
            visible: root.player.hasTrack
            width: Math.min(specLbl.implicitWidth + 24, parent.width - 120)
            height: 26
            radius: 13
            color: root.theme.bgChip
            border.color: root.theme.borderGlass
            border.width: 1

            Label {
                id: specLbl
                anchors.fill: parent
                anchors.leftMargin: 12
                anchors.rightMargin: 12
                verticalAlignment: Text.AlignVCenter
                horizontalAlignment: Text.AlignHCenter
                text: root.formatAudioSpecFn(root.player.currentFormat, root.player.sampleRate, root.player.channels)
                color: root.theme.textSecondary
                font.pixelSize: 11
                font.weight: Font.Medium
                font.letterSpacing: 0.3
                elide: Text.ElideRight
            }
        }

        IconButton {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: 4
            theme: root.theme
            size: 40
            iconSize: 18
            icon: root.theme.isLight ? "sun" : (root.theme.isOled ? "contrast" : "moon")
            tooltip: qsTr("Theme: %1 (click to switch)").arg(root.player.themeDisplayName)
            onClicked: root.player.cycleThemeMode()
        }
    }

    // ── Content: artwork + info / controls ──
    Item {
        id: content
        anchors.top: header.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.topMargin: root.wide ? 8 : 12
        anchors.leftMargin: root.wide ? 56 : 20
        anchors.rightMargin: root.wide ? 56 : 20
        anchors.bottomMargin: root.wide ? 48 : 24

        readonly property real gap: root.wide ? 64 : 28
        readonly property real infoWidth: root.wide
            ? Math.min(460, (width - gap) * 0.5)
            : Math.min(width, 520)
        readonly property real artSize: root.wide
            ? Math.max(0, Math.min(height, width - infoWidth - gap, 560))
            : Math.max(0, Math.min(width, height - info.implicitHeight - gap, 440))
        // Wide: art + info centered as one group. Narrow: art fills the space above the info.
        readonly property real groupX: root.wide ? (width - (artSize + gap + infoWidth)) / 2 : 0

        Item {
            id: artCard
            width: content.artSize
            height: width
            visible: width >= 80
            x: root.wide ? content.groupX : (content.width - width) / 2
            y: root.wide
               ? (content.height - height) / 2
               : Math.max(0, (content.height - info.implicitHeight - content.gap - height) / 2)

            // Playful breath: the cover settles back a little while paused.
            scale: root.player.playing || !root.player.hasTrack ? 1.0 : 0.9
            Behavior on scale { NumberAnimation { duration: 520; easing.type: Easing.OutBack; easing.overshoot: 1.4 } }

            // Glow source: a blurred copy of the cover (or the accent gradient) bleeds out behind it.
            Item {
                id: glowSource
                anchors.fill: parent
                visible: false

                CrossfadeImage {
                    id: glowImage
                    anchors.fill: parent
                    source: root.artUrl
                    sourceSize: 96
                    duration: 700
                }

                Rectangle {
                    anchors.fill: parent
                    z: -1
                    radius: root.theme.radiusLg
                    opacity: glowImage.hasImage ? 0.0 : 1.0
                    Behavior on opacity { NumberAnimation { duration: 700; easing.type: Easing.InOutQuad } }
                    gradient: Gradient {
                        orientation: Gradient.Horizontal
                        GradientStop { position: 0.0; color: root.theme.accent }
                        GradientStop { position: 1.0; color: root.theme.accentAlt }
                    }
                }
            }

            MultiEffect {
                anchors.fill: parent
                anchors.leftMargin: -22
                anchors.rightMargin: -22
                anchors.topMargin: -6
                anchors.bottomMargin: -36
                source: glowSource
                visible: root.glowStrength > 0.001
                autoPaddingEnabled: true
                blurEnabled: true
                blur: 1.0
                blurMax: 64
                blurMultiplier: 1.2 + root.glowStrength
                saturation: 0.75
                brightness: 0.16 * Math.min(1.6, root.glowGain)
                opacity: Math.min(1.0, root.glowGain * (root.player.playing ? 0.9 : 0.55))
                Behavior on opacity { NumberAnimation { duration: 600; easing.type: Easing.OutCubic } }
            }

            ArtworkImage {
                anchors.fill: parent
                theme: root.theme
                source: root.artUrl
                radius: root.theme.radiusLg
                sourceSize: 1024
                fadeDuration: 500
            }
        }

        ColumnLayout {
            id: info
            width: content.infoWidth
            x: root.wide ? content.groupX + content.artSize + content.gap : (content.width - width) / 2
            y: root.wide ? (content.height - implicitHeight) / 2 : content.height - implicitHeight
            spacing: 0

            // Title, artist, album
            Label {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                text: root.player.hasTrack ? root.player.currentTitle : qsTr("Nothing playing")
                color: root.theme.textPrimary
                font.pixelSize: root.wide ? 28 : 22
                font.weight: Font.Bold
                wrapMode: Text.Wrap
                maximumLineCount: 2
                elide: Text.ElideRight
            }

            Label {
                Layout.fillWidth: true
                Layout.topMargin: 6
                horizontalAlignment: Text.AlignHCenter
                text: root.player.hasTrack ? root.player.currentArtist : qsTr("Pick a song and let it glow.")
                color: root.player.hasTrack ? root.theme.textSecondary : root.theme.textMuted
                font.pixelSize: root.wide ? 17 : 15
                font.weight: Font.Medium
                elide: Text.ElideRight
            }

            Label {
                Layout.fillWidth: true
                Layout.topMargin: 3
                visible: root.player.hasTrack && root.player.currentAlbum.length > 0
                horizontalAlignment: Text.AlignHCenter
                text: root.player.currentAlbum
                color: root.theme.textMuted
                font.pixelSize: 13
                elide: Text.ElideRight
            }

            // Waveform scrubber with timestamps
            WaveformScrubber {
                id: scrubber
                Layout.fillWidth: true
                Layout.topMargin: root.wide ? 32 : 24
                Layout.preferredHeight: 56
                theme: root.theme
                peaks: root.waveformPeaks
                positionSecs: root.player.positionSecs
                durationSecs: root.player.durationSecs
                interactive: root.player.hasTrack
                loading: root.player.waveformLoading
                compact: true
                formatTimeFn: root.formatTimeFn
                onSeekRequested: function(targetSecs) {
                    root.player.seekTo(targetSecs)
                }
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: 4
                Layout.leftMargin: 4
                Layout.rightMargin: 4

                Label {
                    text: root.formatTimeFn(scrubber.displaySecs)
                    color: root.theme.textSecondary
                    font.pixelSize: 12
                    font.weight: Font.Medium
                    font.features: { "tnum": 1 }
                }

                Label {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    opacity: root.player.waveformLoading && root.player.hasTrack ? 1.0 : 0.0
                    Behavior on opacity { NumberAnimation { duration: 220 } }
                    text: qsTr("Analyzing waveform…")
                    color: root.theme.textMuted
                    font.pixelSize: 11
                    elide: Text.ElideRight
                }

                Label {
                    text: root.formatTimeFn(root.player.durationSecs)
                    color: root.theme.textMuted
                    font.pixelSize: 12
                    font.weight: Font.Medium
                    font.features: { "tnum": 1 }
                }
            }

            // Transport
            Row {
                Layout.alignment: Qt.AlignHCenter
                Layout.topMargin: root.wide ? 22 : 16
                spacing: root.wide ? 18 : 10

                IconButton {
                    anchors.verticalCenter: parent.verticalCenter
                    theme: root.theme
                    size: 44
                    iconSize: 19
                    icon: "shuffle"
                    active: root.player.shuffleMode !== "Off"
                    tooltip: qsTr("Shuffle: %1").arg(root.player.shuffleMode)
                    tooltipShortcut: "S"
                    onClicked: root.player.cycleShuffleMode()
                }

                IconButton {
                    anchors.verticalCenter: parent.verticalCenter
                    theme: root.theme
                    size: 52
                    iconSize: 24
                    icon: "previous"
                    enabled: root.player.canGoPrevious || root.player.hasTrack
                    tooltip: qsTr("Previous track")
                    tooltipShortcut: "Ctrl+Left"
                    onClicked: root.player.previousTrack()
                }

                IconButton {
                    anchors.verticalCenter: parent.verticalCenter
                    theme: root.theme
                    primary: true
                    size: 72
                    iconSize: 28
                    icon: root.player.playing ? "pause" : "play"
                    enabled: root.player.hasTrack
                    tooltip: root.player.playing ? qsTr("Pause") : qsTr("Play")
                    tooltipShortcut: "Space"
                    onClicked: root.player.togglePlayback()
                }

                IconButton {
                    anchors.verticalCenter: parent.verticalCenter
                    theme: root.theme
                    size: 52
                    iconSize: 24
                    icon: "next"
                    enabled: root.player.canGoNext
                    tooltip: qsTr("Next track")
                    tooltipShortcut: "Ctrl+Right"
                    onClicked: root.player.nextTrack()
                }

                IconButton {
                    anchors.verticalCenter: parent.verticalCenter
                    theme: root.theme
                    size: 44
                    iconSize: 19
                    icon: root.player.repeatMode === "One" ? "repeat-one" : "repeat"
                    active: root.player.repeatMode !== "Off"
                    tooltip: qsTr("Repeat: %1").arg(root.player.repeatMode)
                    tooltipShortcut: "R"
                    onClicked: root.player.cycleRepeatMode()
                }
            }

            // Volume
            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: root.wide ? 24 : 18
                spacing: 8

                VolumeControl {
                    id: volumeControl
                    Layout.fillWidth: true
                    // Ignore the implicit width so the stretched rail doesn't feed back into the layout
                    Layout.preferredWidth: 1
                    theme: root.theme
                    volume: root.player.volume
                    sliderWidth: Math.max(60, width - 38)
                    onMuteToggled: root.muteToggled()
                    onVolumeMoved: function(value) { root.volumeMoved(value) }
                }

                Label {
                    Layout.preferredWidth: 36
                    horizontalAlignment: Text.AlignRight
                    text: Math.round(volumeControl.shownValue * 100) + "%"
                    color: root.theme.textMuted
                    font.pixelSize: 12
                    font.weight: Font.Medium
                    font.features: { "tnum": 1 }
                }
            }

            // Quick actions: speed · EQ · queue
            Row {
                Layout.alignment: Qt.AlignHCenter
                Layout.topMargin: root.wide ? 20 : 14
                spacing: 8

                IconButton {
                    id: speedButton
                    theme: root.theme
                    tonal: true
                    size: 34
                    iconSize: 15
                    icon: "gauge"
                    text: (Math.abs(root.player.playbackSpeed - Math.round(root.player.playbackSpeed)) < 0.001
                           ? root.player.playbackSpeed.toFixed(1)
                           : ("" + root.player.playbackSpeed)) + "×"
                    active: Math.abs(root.player.playbackSpeed - 1.0) > 0.01
                    tooltip: qsTr("Playback speed")
                    onClicked: speedMenu.popup(speedButton, 0, -speedMenu.implicitHeight - 6)

                    Menu {
                        id: speedMenu
                        Repeater {
                            model: root.speedOptions
                            MenuItem {
                                required property var modelData
                                text: modelData + "×"
                                checkable: true
                                checked: Math.abs(modelData - root.player.playbackSpeed) < 0.02
                                onTriggered: root.player.applyPlaybackSpeed(modelData)
                            }
                        }
                    }
                }

                IconButton {
                    theme: root.theme
                    tonal: true
                    size: 34
                    iconSize: 15
                    icon: "equalizer"
                    text: root.player.eqBypassed ? qsTr("EQ off") : root.player.activeEqPreset
                    tooltip: qsTr("Open equalizer")
                    onClicked: {
                        root.closeRequested()
                        root.openEqualizerRequested()
                    }
                }

                IconButton {
                    theme: root.theme
                    tonal: true
                    size: 34
                    iconSize: 15
                    icon: "queue"
                    text: root.player.queueCount > 0 ? qsTr("Queue · %1").arg(root.player.queueCount) : qsTr("Queue")
                    tooltip: qsTr("Open playback queue")
                    tooltipShortcut: "Q"
                    onClicked: {
                        root.closeRequested()
                        root.openQueueRequested()
                    }
                }
            }
        }
    }
}
