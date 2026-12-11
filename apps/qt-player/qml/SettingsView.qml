import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Music.Player

// Settings page (a main nav tab). The Equalizer lives here as a sub-page:
// `page` is "" for the settings list or "equalizer" for the EQ.
Item {
    id: root

    required property var player
    required property var theme
    required property var foldersModel
    required property var themeOptions
    property bool isCompact: false
    property string page: ""

    signal requestAddFolder()
    signal requestOpenFile()
    signal requestOpenShortcuts()

    readonly property string eqStatusText: player.eqBypassed
        ? qsTr("Off")
        : (player.eqModified ? qsTr("%1 (edited)").arg(player.activeEqPreset) : player.activeEqPreset)

    // Labeled 0..1 strength slider for a visual effect ("Off" at 0)
    component EffectSlider: ColumnLayout {
        id: effect
        property string label: ""
        property string hint: ""
        property real value: 0.0
        signal moved(real newValue)
        spacing: 2

        RowLayout {
            Layout.fillWidth: true

            Label {
                Layout.fillWidth: true
                text: effect.label
                color: root.theme.textSecondary
                font.pixelSize: 12
            }

            Label {
                text: effectSlider.value <= 0.001 ? qsTr("Off") : qsTr("%1%").arg(Math.round(effectSlider.value * 100))
                color: root.theme.textMuted
                font.pixelSize: 12
                font.features: { "tnum": 1 }
            }
        }

        Slider {
            id: effectSlider
            Layout.fillWidth: true
            from: 0.0
            to: 1.0
            stepSize: 0.05
            value: effect.value
            Accessible.role: Accessible.Slider
            Accessible.name: qsTr("%1 strength, %2 percent").arg(effect.label).arg(Math.round(value * 100))
            onMoved: effect.moved(value)
        }

        Label {
            Layout.fillWidth: true
            text: effect.hint
            color: root.theme.textMuted
            font.pixelSize: 11
            wrapMode: Text.Wrap
        }
    }
    ScrollView {
        id: settingsScrollView
        anchors.fill: parent
        visible: root.page === ""
        clip: true

        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
        ScrollBar.vertical: OverlayScrollBar {
            parent: settingsScrollView
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.right: parent.right
        }

        Flickable {
            id: settingsFlick
            contentWidth: width
            contentHeight: settingsContent.implicitHeight
            flickableDirection: Flickable.VerticalFlick
            boundsBehavior: Flickable.StopAtBounds
            Component.onCompleted: ScrollPhysics.installOverscrollFilter(settingsFlick)

            ColumnLayout {
                id: settingsContent
                // Keep rows readable on wide desktop windows.
                width: Math.min(settingsFlick.width, 640)
                spacing: 16

                // Audio section: entry point into the Equalizer sub-page
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Label {
                        text: qsTr("Audio")
                        color: root.theme.textPrimary
                        font.pixelSize: 14
                        font.weight: Font.DemiBold
                    }

                    Rectangle {
                        id: eqRow
                        Layout.fillWidth: true
                        implicitHeight: 56
                        radius: 8
                        color: eqRowMouse.pressed ? root.theme.bgPressed
                             : (eqRowMouse.containsMouse ? root.theme.bgHover : root.theme.bgSurfaceAlt)
                        border.color: eqRow.activeFocus ? root.theme.focusRing : root.theme.borderSubtle
                        border.width: eqRow.activeFocus ? 2 : 1
                        activeFocusOnTab: true
                        Behavior on color { ColorAnimation { duration: 120 } }

                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("Equalizer, %1").arg(root.eqStatusText)
                        Accessible.onPressAction: root.page = "equalizer"
                        Keys.onSpacePressed: root.page = "equalizer"
                        Keys.onReturnPressed: root.page = "equalizer"

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 14
                            anchors.rightMargin: 10
                            spacing: 12

                            Glyph {
                                Layout.preferredWidth: 18
                                Layout.preferredHeight: 18
                                name: "equalizer"
                                color: root.theme.accentBright
                            }

                            Label {
                                Layout.fillWidth: true
                                text: qsTr("Equalizer")
                                color: root.theme.textPrimary
                                font.pixelSize: 13
                                font.weight: Font.Medium
                            }

                            Label {
                                text: root.eqStatusText
                                color: root.player.eqBypassed ? root.theme.textMuted : root.theme.textSecondary
                                font.pixelSize: 12
                                elide: Text.ElideRight
                                Layout.maximumWidth: 200
                            }

                            Glyph {
                                Layout.preferredWidth: 16
                                Layout.preferredHeight: 16
                                name: "chevron-right"
                                color: root.theme.textMuted
                            }
                        }

                        MouseArea {
                            id: eqRowMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.page = "equalizer"
                        }
                    }
                }

                // Appearance section
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Label {
                        text: qsTr("Appearance")
                        color: root.theme.textPrimary
                        font.pixelSize: 14
                        font.weight: Font.DemiBold
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: appearanceCol.implicitHeight + 24
                        radius: 8
                        color: root.theme.bgSurfaceAlt
                        border.color: root.theme.borderSubtle
                        border.width: 1

                        ColumnLayout {
                            id: appearanceCol
                            anchors.fill: parent
                            anchors.margins: 12
                            spacing: 8

                            Label {
                                text: qsTr("Theme")
                                color: root.theme.textSecondary
                                font.pixelSize: 12
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 6

                                Repeater {
                                    model: root.themeOptions
                                    delegate: Button {
                                        required property var modelData
                                        Layout.fillWidth: true
                                        implicitHeight: 34
                                        text: modelData.label
                                        highlighted: root.player.themeMode === modelData.key
                                        Accessible.role: Accessible.Button
                                        Accessible.name: qsTr("Switch to %1 theme").arg(modelData.label)
                                        Accessible.checked: root.player.themeMode === modelData.key
                                        onClicked: root.player.applyThemeMode(modelData.key)
                                    }
                                }
                            }

                            EffectSlider {
                                Layout.fillWidth: true
                                Layout.topMargin: 6
                                label: qsTr("Background blur")
                                hint: qsTr("Blurred album art tinting the window behind everything.")
                                value: root.player.blurStrength
                                onMoved: function(v) { root.player.applyBlurStrength(v) }
                            }

                            EffectSlider {
                                Layout.fillWidth: true
                                Layout.topMargin: 4
                                label: qsTr("Artwork glow")
                                hint: qsTr("Colored halo around the Now Playing album art.")
                                value: root.player.glowStrength
                                onMoved: function(v) { root.player.applyGlowStrength(v) }
                            }

                            EffectSlider {
                                Layout.fillWidth: true
                                Layout.topMargin: 4
                                enabled: root.player.glowStrength > 0.001
                                label: qsTr("Hover glow")
                                hint: qsTr("How much brighter the glow gets while you hover the cover. Max is really bright.")
                                value: root.player.glowHoverStrength
                                onMoved: function(v) { root.player.applyGlowHoverStrength(v) }
                            }

                            Label {
                                Layout.fillWidth: true
                                text: qsTr("Turn effects off to save battery.")
                                color: root.theme.textMuted
                                font.pixelSize: 11
                                wrapMode: Text.Wrap
                            }
                        }
                    }
                }

                // Library & Files section
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Label {
                        text: qsTr("Library & Files")
                        color: root.theme.textPrimary
                        font.pixelSize: 14
                        font.weight: Font.DemiBold
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: libraryCol.implicitHeight + 24
                        radius: 8
                        color: root.theme.bgSurfaceAlt
                        border.color: root.theme.borderSubtle
                        border.width: 1

                        ColumnLayout {
                            id: libraryCol
                            anchors.fill: parent
                            anchors.margins: 12
                            spacing: 10

                            // Library totals
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8

                                Repeater {
                                    model: [
                                        { value: root.player.libraryTrackCount, label: qsTr("Songs") },
                                        { value: root.player.libraryAlbumCount, label: qsTr("Albums") },
                                        { value: root.player.libraryArtistCount, label: qsTr("Artists") }
                                    ]
                                    delegate: Rectangle {
                                        required property var modelData
                                        Layout.fillWidth: true
                                        implicitHeight: statCol.implicitHeight + 16
                                        radius: 8
                                        color: root.theme.bgChip
                                        border.color: root.theme.borderGlass
                                        border.width: 1

                                        Accessible.role: Accessible.StaticText
                                        Accessible.name: qsTr("%1 %2").arg(modelData.value).arg(modelData.label)

                                        ColumnLayout {
                                            id: statCol
                                            anchors.centerIn: parent
                                            spacing: 0

                                            Label {
                                                Layout.alignment: Qt.AlignHCenter
                                                text: Number(modelData.value).toLocaleString(Qt.locale(), "f", 0)
                                                color: root.theme.textPrimary
                                                font.pixelSize: 18
                                                font.weight: Font.DemiBold
                                                font.features: { "tnum": 1 }
                                            }

                                            Label {
                                                Layout.alignment: Qt.AlignHCenter
                                                text: modelData.label
                                                color: root.theme.textMuted
                                                font.pixelSize: 11
                                                font.weight: Font.Medium
                                            }
                                        }
                                    }
                                }
                            }

                            Label {
                                visible: root.player.libraryScanning
                                Layout.fillWidth: true
                                text: root.player.libraryScanTotal > 0
                                      ? qsTr("Scanning %1 / %2 files…").arg(root.player.libraryScanProcessed).arg(root.player.libraryScanTotal)
                                      : qsTr("Scanning watched folders in background…")
                                color: root.theme.accentBright
                                font.pixelSize: 12
                                font.weight: Font.Medium
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8

                                Label {
                                    Layout.fillWidth: true
                                    text: qsTr("Watched Music Folders (%1)").arg(root.foldersModel.length)
                                    color: root.theme.textSecondary
                                    font.pixelSize: 12
                                }

                                Button {
                                    text: qsTr("Rescan")
                                    enabled: !root.player.libraryScanning && root.foldersModel.length > 0
                                    onClicked: root.player.rescanLibrary()
                                }

                                Button {
                                    text: qsTr("Add Folder...")
                                    highlighted: true
                                    onClicked: root.requestAddFolder()
                                }
                            }

                            Label {
                                visible: root.foldersModel.length === 0
                                Layout.fillWidth: true
                                text: qsTr("No watched folders yet. Add a folder to automatically scan and watch for audio files.")
                                color: root.theme.textMuted
                                font.pixelSize: 12
                                wrapMode: Text.Wrap
                            }

                            Repeater {
                                model: root.foldersModel
                                delegate: RowLayout {
                                    required property string modelData
                                    Layout.fillWidth: true
                                    spacing: 8

                                    Label {
                                        Layout.fillWidth: true
                                        text: modelData
                                        color: root.theme.textPrimary
                                        font.pixelSize: 12
                                        elide: Text.ElideMiddle
                                    }

                                    Button {
                                        text: qsTr("Remove")
                                        Accessible.role: Accessible.Button
                                        Accessible.name: qsTr("Remove watched folder %1").arg(modelData)
                                        onClicked: root.player.removeMusicFolder(modelData)
                                    }
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                height: 1
                                color: root.theme.borderSubtle
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8

                                Label {
                                    Layout.fillWidth: true
                                    text: qsTr("Play a single local file without adding a folder")
                                    color: root.theme.textSecondary
                                    font.pixelSize: 12
                                    wrapMode: Text.Wrap
                                }

                                Button {
                                    text: qsTr("Open Audio File...")
                                    onClicked: root.requestOpenFile()
                                }
                            }
                        }
                    }
                }

                // Help section
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Label {
                        text: qsTr("Help")
                        color: root.theme.textPrimary
                        font.pixelSize: 14
                        font.weight: Font.DemiBold
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: helpRow.implicitHeight + 24
                        radius: 8
                        color: root.theme.bgSurfaceAlt
                        border.color: root.theme.borderSubtle
                        border.width: 1

                        RowLayout {
                            id: helpRow
                            anchors.fill: parent
                            anchors.margins: 12
                            spacing: 8

                            Label {
                                Layout.fillWidth: true
                                text: qsTr("View all keyboard shortcuts and touch gestures")
                                color: root.theme.textSecondary
                                font.pixelSize: 12
                                wrapMode: Text.Wrap
                            }

                            Button {
                                text: qsTr("Keyboard Shortcuts...")
                                onClicked: root.requestOpenShortcuts()
                            }
                        }
                    }
                }
            }
        }
    }

    // Equalizer sub-page
    ColumnLayout {
        anchors.fill: parent
        visible: root.page === "equalizer"
        spacing: 12

        RowLayout {
            Layout.fillWidth: true
            spacing: 10

            // Back to the settings list
            Rectangle {
                id: backButton
                implicitWidth: backRow.implicitWidth + 20
                implicitHeight: 32
                radius: height / 2
                color: backMouse.pressed ? root.theme.bgPressed
                     : (backMouse.containsMouse ? root.theme.bgHover : root.theme.bgChip)
                border.color: backButton.activeFocus ? root.theme.focusRing : root.theme.borderGlass
                border.width: backButton.activeFocus ? 2 : 1
                activeFocusOnTab: true
                Behavior on color { ColorAnimation { duration: 120 } }

                Accessible.role: Accessible.Button
                Accessible.name: qsTr("Back to Settings")
                Accessible.onPressAction: root.page = ""
                Keys.onSpacePressed: root.page = ""
                Keys.onReturnPressed: root.page = ""

                Row {
                    id: backRow
                    anchors.centerIn: parent
                    spacing: 4

                    Glyph {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 16
                        height: 16
                        name: "chevron-left"
                        color: root.theme.textSecondary
                    }

                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        text: qsTr("Settings")
                        color: root.theme.textSecondary
                        font.pixelSize: 13
                        font.weight: Font.Medium
                    }
                }

                MouseArea {
                    id: backMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.page = ""
                }
            }

            Label {
                Layout.fillWidth: true
                text: qsTr("Equalizer")
                color: root.theme.textPrimary
                font.pixelSize: 16
                font.weight: Font.DemiBold
                elide: Text.ElideRight
                Accessible.role: Accessible.Heading
            }
        }

        EqualizerView {
            Layout.fillWidth: true
            Layout.fillHeight: true
            player: root.player
            theme: root.theme
            isCompact: root.isCompact
        }
    }
}
