import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Music.Player

Item {
    id: root

    required property var player
    required property var theme
    required property bool isCompact

    property var profilesModel: []
    property var eqState: ({
        activeName: "Flat",
        builtIn: true,
        modified: false,
        bypassed: false,
        preampDb: 0.0,
        frequencies: [31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000],
        gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
        curveDb: []
    })

    readonly property var bandLabels: [
        "31", "62", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"
    ]

    function formatDb(val) {
        if (!isFinite(val) || Math.abs(val) < 0.05)
            return "0.0"
        return (val > 0 ? "+" : "") + val.toFixed(1)
    }

    function refreshEq() {
        try {
            profilesModel = JSON.parse(player.eqProfilesJson())
            eqState = JSON.parse(player.eqStateJson())
        } catch (err) {
            profilesModel = []
        }
        if (responseCanvas) {
            responseCanvas.requestPaint()
        }
    }

    Connections {
        target: root.player
        function onEqRevisionChanged() {
            root.refreshEq()
        }
    }

    Connections {
        target: root.theme
        function onModeChanged() {
            if (responseCanvas) {
                responseCanvas.requestPaint()
            }
        }
        // Cover-art accent drifting between songs
        function onAccentChanged() {
            if (responseCanvas) {
                responseCanvas.requestPaint()
            }
        }
    }

    Component.onCompleted: refreshEq()

    // Save As Custom Profile Dialog
    Dialog {
        id: saveCustomDialog
        title: qsTr("Save Custom EQ Profile")
        modal: true
        anchors.centerIn: Overlay.overlay
        standardButtons: Dialog.Ok | Dialog.Cancel
        width: Math.min(Overlay.overlay ? Overlay.overlay.width - 32 : 360, 380)

        onOpened: {
            customNameField.text = ""
            customNameField.forceActiveFocus()
        }

        onAccepted: {
            var trimmed = customNameField.text.trim()
            if (trimmed.length > 0) {
                player.createCustomEqProfile(trimmed)
                root.refreshEq()
            }
        }

        ColumnLayout {
            width: parent.width
            spacing: 8

            Label {
                Layout.fillWidth: true
                text: qsTr("Save the current preamp and 10-band gains as a persistent custom profile. Built-in presets are never modified.")
                color: root.theme.textSecondary
                font.pixelSize: 12
                wrapMode: Text.Wrap
            }

            TextField {
                id: customNameField
                Layout.fillWidth: true
                placeholderText: qsTr("Profile name (e.g. Studio Headphones)")
                onAccepted: saveCustomDialog.accept()
            }
        }
    }

    // Rename Custom Profile Dialog
    Dialog {
        id: renameCustomDialog
        title: qsTr("Rename Custom EQ Profile")
        modal: true
        anchors.centerIn: Overlay.overlay
        standardButtons: Dialog.Ok | Dialog.Cancel
        width: Math.min(Overlay.overlay ? Overlay.overlay.width - 32 : 360, 380)

        onOpened: {
            renameProfileField.text = player.activeEqPreset
            renameProfileField.selectAll()
            renameProfileField.forceActiveFocus()
        }

        onAccepted: {
            var trimmed = renameProfileField.text.trim()
            if (trimmed.length > 0) {
                player.renameCustomEqProfile(player.activeEqPreset, trimmed)
                root.refreshEq()
            }
        }

        TextField {
            id: renameProfileField
            width: parent.width
            placeholderText: qsTr("New profile name")
            onAccepted: renameCustomDialog.accept()
        }
    }

    // Delete Custom Profile Confirmation Dialog
    Dialog {
        id: deleteCustomDialog
        title: qsTr("Delete Custom EQ Profile?")
        modal: true
        anchors.centerIn: Overlay.overlay
        standardButtons: Dialog.Yes | Dialog.Cancel
        width: Math.min(Overlay.overlay ? Overlay.overlay.width - 32 : 360, 380)

        onAccepted: {
            player.deleteCustomEqProfile(player.activeEqPreset)
            root.refreshEq()
        }

        Label {
            width: parent.width
            text: qsTr("Delete custom EQ profile \"%1\"?").arg(player.activeEqPreset)
            color: root.theme.textPrimary
            wrapMode: Text.Wrap
        }
    }

    Flickable {
        id: eqScroll
        anchors.fill: parent
        clip: true
        contentWidth: width
        contentHeight: eqLayout.implicitHeight + 16
        boundsBehavior: (Qt.platform.os === "ios" || Qt.platform.os === "android") ? Flickable.DragAndOvershootBounds : Flickable.StopAtBounds
        rebound: Transition { NumberAnimation { properties: "x,y"; duration: 420; easing.type: Easing.OutQuint } }
        Component.onCompleted: ScrollPhysics.installOverscrollFilter(eqScroll)
        ScrollBar.vertical: OverlayScrollBar {
            policy: eqScroll.contentHeight + eqScroll.topMargin + eqScroll.bottomMargin > eqScroll.height + 0.5
                ? ScrollBar.AsNeeded
                : ScrollBar.AlwaysOff
        }

        ColumnLayout {
            id: eqLayout
            width: eqScroll.width
            spacing: 14

            // Top bar: Bypass toggle + Limiter status + Custom Profile actions
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: topBarFlow.implicitHeight + 24
                radius: 10
                color: root.theme.bgPanel
                border.color: root.theme.borderGlass
                border.width: 1

                Flow {
                    id: topBarFlow
                    anchors.fill: parent
                    anchors.margins: 12
                    spacing: 10

                    RowLayout {
                        spacing: 8

                        Switch {
                            id: eqActiveSwitch
                            checked: !player.eqBypassed
                            text: player.eqBypassed ? qsTr("EQ Bypassed") : qsTr("10-Band EQ Active")
                            Accessible.role: Accessible.CheckBox
                            Accessible.name: qsTr("Enable 10-band equalizer")
                            onToggled: player.setEqBypass(!checked)
                        }
                    }

                    // Live clipping protection readout
                    Rectangle {
                        radius: 14
                        color: player.eqLimiterReductionDb < -0.1 ? root.theme.warningBg : root.theme.bgChip
                        border.color: player.eqLimiterReductionDb < -0.1 ? root.theme.warningBorder : root.theme.borderGlass
                        implicitWidth: limLbl.implicitWidth + 18
                        implicitHeight: 30

                        Label {
                            id: limLbl
                            anchors.centerIn: parent
                            text: player.eqLimiterReductionDb < -0.1
                                  ? qsTr("Clipping Protection: %1 dB").arg(player.eqLimiterReductionDb.toFixed(1))
                                  : qsTr("Clipping Protection: Ready")
                            color: player.eqLimiterReductionDb < -0.1 ? root.theme.warningText : root.theme.textSecondary
                            font.pixelSize: 11
                            font.weight: Font.Medium
                        }
                    }

                    Button {
                        text: qsTr("Save As Custom...")
                        highlighted: player.eqModified
                        onClicked: saveCustomDialog.open()
                    }

                    Button {
                        text: qsTr("Rename")
                        enabled: !player.eqActiveBuiltIn
                        onClicked: renameCustomDialog.open()
                    }

                    Button {
                        text: qsTr("Delete")
                        enabled: !player.eqActiveBuiltIn
                        onClicked: deleteCustomDialog.open()
                    }

                    Button {
                        text: player.eqActiveBuiltIn ? qsTr("Reset Preset") : qsTr("Flatten")
                        onClicked: player.resetEqToActive()
                    }
                }
            }

            // Built-in presets & Custom profiles bar
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: presetsCol.implicitHeight + 24
                radius: 10
                color: root.theme.bgPanel
                border.color: root.theme.borderGlass
                border.width: 1

                ColumnLayout {
                    id: presetsCol
                    anchors.fill: parent
                    anchors.margins: 12
                    spacing: 8

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 8

                        Label {
                            text: qsTr("Presets & Custom Profiles")
                            color: root.theme.textPrimary
                            font.pixelSize: 13
                            font.weight: Font.DemiBold
                        }

                        Label {
                            visible: player.eqModified && player.eqActiveBuiltIn
                            text: qsTr("• Unsaved tweak (built-in preset stays intact)")
                            color: root.theme.accentBright
                            font.pixelSize: 12
                            elide: Text.ElideRight
                            Layout.fillWidth: true
                        }
                    }

                    Flow {
                        Layout.fillWidth: true
                        spacing: 8

                        Repeater {
                            model: root.profilesModel
                            delegate: Button {
                                required property var modelData
                                readonly property bool isActive: player.activeEqPreset === modelData.name
                                text: modelData.builtIn
                                      ? modelData.name
                                      : qsTr("%1 ★").arg(modelData.name)
                                highlighted: isActive
                                Accessible.role: Accessible.Button
                                Accessible.name: qsTr("%1 equalizer preset%2")
                                    .arg(modelData.name)
                                    .arg(isActive ? qsTr(", active") : "")
                                onClicked: player.selectEqPreset(modelData.name)
                            }
                        }
                    }
                }
            }

            // Live Biquad Frequency Response Curve
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: root.isCompact ? 130 : 165
                radius: 10
                color: root.theme.bgChip
                border.color: root.theme.borderGlass
                border.width: 1

                Canvas {
                    id: responseCanvas
                    anchors.fill: parent
                    anchors.margins: 10
                    opacity: player.eqBypassed ? 0.38 : 1.0

                    Accessible.role: Accessible.Graphic
                    Accessible.name: qsTr("Equalizer frequency response curve")

                    onWidthChanged: requestPaint()
                    onHeightChanged: requestPaint()

                    onPaint: {
                        var ctx = getContext("2d")
                        ctx.reset()
                        var w = width
                        var h = height
                        if (w <= 4 || h <= 4)
                            return

                        var padLeft = 34
                        var padRight = 10
                        var padTop = 10
                        var padBottom = 18
                        var plotW = w - padLeft - padRight
                        var plotH = h - padTop - padBottom
                        var maxDb = 15.0

                        function dbToY(db) {
                            var clamped = Math.max(-maxDb, Math.min(maxDb, db))
                            return padTop + plotH * (0.5 - clamped / (2.0 * maxDb))
                        }

                        // Horizontal dB grid lines
                        var dbTicks = [12, 6, 0, -6, -12]
                        ctx.font = "10px monospace"
                        ctx.textAlign = "right"
                        ctx.textBaseline = "middle"
                        for (var i = 0; i < dbTicks.length; i++) {
                            var tick = dbTicks[i]
                            var y = dbToY(tick)
                            ctx.strokeStyle = tick === 0 ? root.theme.eqGridZero : root.theme.eqGridMinor
                            ctx.lineWidth = tick === 0 ? 1.5 : 1.0
                            ctx.beginPath()
                            ctx.moveTo(padLeft, y)
                            ctx.lineTo(w - padRight, y)
                            ctx.stroke()

                            ctx.fillStyle = root.theme.textMuted
                            ctx.fillText((tick > 0 ? "+" : "") + tick, padLeft - 6, y)
                        }

                        // Vertical octave lines for the 10 bands
                        var minLog = Math.log(20.0)
                        var maxLog = Math.log(20000.0)
                        var freqs = root.eqState.frequencies || []
                        ctx.textAlign = "center"
                        ctx.textBaseline = "top"
                        for (var b = 0; b < freqs.length; b++) {
                            var fx = padLeft + plotW * ((Math.log(freqs[b]) - minLog) / (maxLog - minLog))
                            ctx.strokeStyle = root.theme.eqGridMinor
                            ctx.lineWidth = 1.0
                            ctx.beginPath()
                            ctx.moveTo(fx, padTop)
                            ctx.lineTo(fx, h - padBottom)
                            ctx.stroke()

                            ctx.fillStyle = root.theme.textMuted
                            ctx.fillText(root.bandLabels[b], fx, h - padBottom + 4)
                        }

                        // Plot real biquad frequency response curve
                        var curve = root.eqState.curveDb || []
                        if (curve.length >= 2) {
                            var zeroY = dbToY(0)

                            // Subtle fill under curve toward 0 dB line
                            ctx.beginPath()
                            ctx.moveTo(padLeft, zeroY)
                            for (var c = 0; c < curve.length; c++) {
                                var cx = padLeft + plotW * (c / (curve.length - 1))
                                var cy = dbToY(curve[c])
                                ctx.lineTo(cx, cy)
                            }
                            ctx.lineTo(padLeft + plotW, zeroY)
                            ctx.closePath()
                            ctx.fillStyle = player.eqBypassed
                                ? root.theme.eqFillBypassed
                                : root.theme.eqFillActive
                            ctx.fill()

                            // Curve stroke
                            ctx.beginPath()
                            for (var k = 0; k < curve.length; k++) {
                                var px = padLeft + plotW * (k / (curve.length - 1))
                                var py = dbToY(curve[k])
                                if (k === 0)
                                    ctx.moveTo(px, py)
                                else
                                    ctx.lineTo(px, py)
                            }
                            ctx.strokeStyle = player.eqBypassed ? root.theme.textSecondary : root.theme.accentBright
                            ctx.lineWidth = 2.2
                            ctx.stroke()
                        }

                        // Band control points
                        var gains = root.eqState.gains || []
                        var preamp = root.eqState.preampDb || 0.0
                        for (var p = 0; p < freqs.length && p < gains.length; p++) {
                            var bx = padLeft + plotW * ((Math.log(freqs[p]) - minLog) / (maxLog - minLog))
                            var by = dbToY(gains[p] + preamp)
                            ctx.beginPath()
                            ctx.arc(bx, by, 3.5, 0, Math.PI * 2)
                            ctx.fillStyle = player.eqBypassed ? root.theme.textSecondary : root.theme.textAccent
                            ctx.fill()
                        }
                    }
                }
            }

            // Preamp + 10-Band Vertical Sliders
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 276
                radius: 10
                color: root.theme.bgPanel
                border.color: root.theme.borderGlass
                border.width: 1

                Flickable {
                    id: slidersFlick
                    anchors.fill: parent
                    anchors.margins: 12
                    clip: true
                    contentWidth: Math.max(width, slidersRow.implicitWidth)
                    contentHeight: height
                    flickableDirection: Flickable.HorizontalFlick
                    boundsBehavior: (Qt.platform.os === "ios" || Qt.platform.os === "android") ? Flickable.DragAndOvershootBounds : Flickable.StopAtBounds
                    rebound: Transition { NumberAnimation { properties: "x,y"; duration: 420; easing.type: Easing.OutQuint } }
                    Component.onCompleted: ScrollPhysics.installOverscrollFilter(slidersFlick)
                    ScrollBar.horizontal: OverlayScrollBar {
                        policy: slidersFlick.contentWidth > slidersFlick.width + 0.5
                            ? ScrollBar.AsNeeded
                            : ScrollBar.AlwaysOff
                    }

                    RowLayout {
                        id: slidersRow
                        width: Math.max(slidersFlick.width, implicitWidth)
                        height: slidersFlick.height
                        spacing: 6

                        // Preamp Gain column
                        ColumnLayout {
                            Layout.fillHeight: true
                            Layout.preferredWidth: 68
                            spacing: 6

                            Label {
                                Layout.alignment: Qt.AlignHCenter
                                text: qsTr("Preamp")
                                color: root.theme.textAccent
                                font.pixelSize: 11
                                font.weight: Font.DemiBold
                            }

                            ToolButton {
                                Layout.alignment: Qt.AlignHCenter
                                implicitHeight: 24
                                text: root.formatDb(preampSlider.pressed ? preampSlider.value : (root.eqState.preampDb || 0.0)) + " dB"
                                font.pixelSize: 11
                                font.family: "monospace"
                                PillToolTip {
                                    theme: root.theme
                                    hovered: parent.hovered
                                    pressed: parent.pressed
                                    text: qsTr("Click to reset preamp to 0.0 dB")
                                }
                                Accessible.role: Accessible.Button
                                Accessible.name: qsTr("Reset preamp gain to 0 dB")
                                onClicked: player.setEqPreamp(0.0)
                            }

                            Slider {
                                id: preampSlider
                                Layout.alignment: Qt.AlignHCenter
                                Layout.fillHeight: true
                                orientation: Qt.Vertical
                                from: -12.0
                                to: 12.0
                                stepSize: 0.5
                                opacity: player.eqBypassed ? 0.5 : 1.0
                                value: root.eqState.preampDb || 0.0
                                Accessible.role: Accessible.Slider
                                Accessible.name: qsTr("Preamp gain, %1 decibels").arg(root.formatDb(value))

                                Connections {
                                    target: root
                                    function onEqStateChanged() {
                                        if (!preampSlider.pressed) {
                                            preampSlider.value = root.eqState.preampDb || 0.0
                                        }
                                    }
                                }

                                onMoved: player.setEqPreamp(value)
                            }

                            Label {
                                Layout.alignment: Qt.AlignHCenter
                                text: qsTr("Gain")
                                color: root.theme.textSecondary
                                font.pixelSize: 11
                            }
                        }

                        // Divider between preamp and 10 frequency bands
                        Rectangle {
                            Layout.preferredWidth: 1
                            Layout.fillHeight: true
                            Layout.topMargin: 8
                            Layout.bottomMargin: 8
                            Layout.leftMargin: 4
                            Layout.rightMargin: 4
                            color: root.theme.borderSubtle
                        }

                        // 10 Parametric/Graphic EQ Bands
                        Repeater {
                            model: 10
                            delegate: ColumnLayout {
                                id: bandCol
                                required property int index
                                Layout.fillHeight: true
                                Layout.fillWidth: true
                                Layout.minimumWidth: 52
                                spacing: 6

                                readonly property real currentGain: {
                                    var g = root.eqState.gains
                                    return (g && index < g.length) ? g[index] : 0.0
                                }

                                Label {
                                    Layout.alignment: Qt.AlignHCenter
                                    text: "Hz"
                                    visible: false
                                }

                                ToolButton {
                                    Layout.alignment: Qt.AlignHCenter
                                    implicitHeight: 24
                                    text: root.formatDb(bandSlider.pressed ? bandSlider.value : bandCol.currentGain)
                                    font.pixelSize: 11
                                    font.family: "monospace"
                                    PillToolTip {
                                        theme: root.theme
                                        hovered: parent.hovered
                                        pressed: parent.pressed
                                        text: qsTr("Click to reset %1 Hz to 0.0 dB").arg(root.bandLabels[bandCol.index])
                                    }
                                    Accessible.role: Accessible.Button
                                    Accessible.name: qsTr("Reset %1 Hz band to 0 dB").arg(root.bandLabels[bandCol.index])
                                    onClicked: player.setEqBandGain(bandCol.index, 0.0)
                                }

                                Slider {
                                    id: bandSlider
                                    Layout.alignment: Qt.AlignHCenter
                                    Layout.fillHeight: true
                                    orientation: Qt.Vertical
                                    from: -12.0
                                    to: 12.0
                                    stepSize: 0.5
                                    opacity: player.eqBypassed ? 0.5 : 1.0
                                    value: bandCol.currentGain
                                    Accessible.role: Accessible.Slider
                                    Accessible.name: qsTr("%1 Hz band, %2 decibels").arg(root.bandLabels[bandCol.index]).arg(root.formatDb(value))

                                    Connections {
                                        target: root
                                        function onEqStateChanged() {
                                            if (!bandSlider.pressed) {
                                                bandSlider.value = bandCol.currentGain
                                            }
                                        }
                                    }

                                    onMoved: player.setEqBandGain(bandCol.index, value)
                                }

                                Label {
                                    Layout.alignment: Qt.AlignHCenter
                                    text: root.bandLabels[bandCol.index]
                                    color: root.theme.textPrimary
                                    font.pixelSize: 11
                                    font.weight: Font.Medium
                                }
                            }
                        }
                    }
                }
            }

            Label {
                Layout.fillWidth: true
                text: qsTr("Tip: Drag sliders while music is playing for smooth, click-free real-time EQ updates. Click any band dB readout to reset it to 0.0 dB.")
                color: root.theme.textMuted
                font.pixelSize: 12
                wrapMode: Text.Wrap
            }
        }
    }
}
