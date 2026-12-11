import QtQuick

// Design tokens. See docs/DESIGN.md for how these are meant to be used.
// QML hex colors with alpha use the #AARRGGBB form.
QtObject {
    id: root

    // Supported values: "dark", "light", "oled-black"
    property string mode: "dark"

    readonly property bool isLight: mode === "light"
    readonly property bool isOled: mode === "oled-black"
    readonly property bool isDark: !isLight && !isOled

    // Cover-art colors ("#RRGGBB", or "" when the current track has no colorful artwork).
    // Every accent token below takes its hue from these, so buttons, tabs, sliders and the
    // waveform match the album that is playing. Without artwork they fall back to violet/pink.
    property string artworkAccent: ""
    property string artworkAccentAlt: ""

    readonly property color defaultSeed: "#8B5CF6"
    readonly property color defaultSeedAlt: "#EC4899"
    property color seed: artworkAccent.length > 0 ? artworkAccent : defaultSeed
    property color seedAlt: artworkAccentAlt.length > 0 ? artworkAccentAlt
                          : (artworkAccent.length > 0 ? artworkAccent : defaultSeedAlt)
    // Drift between songs together with the artwork crossfade.
    Behavior on seed { ColorAnimation { duration: 700; easing.type: Easing.InOutQuad } }
    Behavior on seedAlt { ColorAnimation { duration: 700; easing.type: Easing.InOutQuad } }

    function _linear(c) {
        return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4)
    }
    function luminance(c) {
        return 0.2126 * _linear(c.r) + 0.7152 * _linear(c.g) + 0.0722 * _linear(c.b)
    }
    function withAlpha(c, a) {
        return Qt.rgba(c.r, c.g, c.b, a)
    }
    // Re-tints a design token with the seed's hue. Lightness is solved so the result has the same
    // luminance as the token, so contrast (e.g. white icons on the play button) holds for any hue.
    // Saturation follows the token, toned down a little for muted covers.
    function tint(seedColor, defaultSeedColor, tokenValue) {
        // Hex strings stay strings inside JS; Qt.tint with a transparent overlay turns them into a color.
        const token = Qt.tint(tokenValue, "transparent")
        if (Qt.colorEqual(seedColor, defaultSeedColor))
            return token
        const hue = seedColor.hslHue < 0 ? 0 : seedColor.hslHue
        const sat = token.hslSaturation * Math.max(0.55, Math.min(1, seedColor.hslSaturation / 0.7))
        const target = luminance(token)
        let lo = 0
        let hi = 1
        for (let i = 0; i < 14; ++i) {
            const mid = (lo + hi) / 2
            if (luminance(Qt.hsla(hue, sat, mid, 1)) < target)
                lo = mid
            else
                hi = mid
        }
        return Qt.hsla(hue, sat, (lo + hi) / 2, token.a)
    }
    function tintA(token) { return tint(seed, defaultSeed, token) }
    function tintB(token) { return tint(seedAlt, defaultSeedAlt, token) }

    // Shape
    readonly property int radiusSm: 6
    readonly property int radiusMd: 10
    readonly property int radiusLg: 16

    // Window & layout surfaces
    readonly property color bgWindow: isLight ? "#F7F6FB" : (isOled ? "#000000" : "#0B0B12")
    readonly property color bgSidebar: isLight ? "#F0EEF7" : (isOled ? "#000000" : "#0F0F18")
    readonly property color bgSurface: isLight ? "#FFFFFF" : (isOled ? "#0A0A10" : "#15151F")
    readonly property color bgSurfaceAlt: isLight ? "#FBFAFE" : (isOled ? "#050508" : "#12121B")
    readonly property color bgElevated: isLight ? "#E9E6F3" : (isOled ? "#14141D" : "#1F1F2C")
    readonly property color bgRowHover: isLight ? "#EEEAF8" : (isOled ? "#111119" : "#191925")
    readonly property color bgRowAlt: isLight ? "#FBFAFE" : (isOled ? "#050508" : "#101018")
    readonly property color bgRowSelected: isLight ? "#E6DEFC" : (isOled ? "#160F2A" : "#221A3A")
    readonly property color bgNowPlaying: isLight ? "#FFFFFF" : (isOled ? "#000000" : "#101019")
    readonly property color bgBottomBar: isLight ? "#F0EEF7" : (isOled ? "#000000" : "#0F0F18")
    readonly property color bgArtwork: isLight ? "#E4E0EF" : (isOled ? "#121219" : "#1E1E2B")
    readonly property color bgHeader: isLight ? "#F0EEF7" : (isOled ? "#08080D" : "#14141E")
    readonly property color bgOverlay: isLight ? "#F7F6FB" : (isOled ? "#000000" : "#0B0B12")

    // Translucent "glass" surfaces that sit on top of the ambient backdrop
    readonly property color bgGlassSidebar: isLight ? "#B3F4F2FA" : (isOled ? "#E6000000" : "#990E0E17")
    readonly property color bgGlassBar: isLight ? "#D9FFFFFF" : (isOled ? "#F2000000" : "#CC0D0D15")
    readonly property color bgHover: isLight ? "#120F0A2A" : "#12FFFFFF"
    readonly property color bgPressed: isLight ? "#1F0F0A2A" : "#1FFFFFFF"
    readonly property color bgChip: isLight ? "#0F0F0A2A" : "#0FFFFFFF"
    // Panels/cards over the ambient backdrop: a faint frost, never an opaque slab
    readonly property color bgPanel: isLight ? "#8CFFFFFF" : (isOled ? "#08FFFFFF" : "#0AFFFFFF")
    // Modal sheets: a frosted panel over a blurred, dimmed copy of the window
    readonly property color bgModal: isLight ? "#EBFFFFFF" : (isOled ? "#F00A0A10" : "#E0181824")
    readonly property color modalScrim: isLight ? "#2E17142B" : (isOled ? "#A6000000" : "#73050509")
    readonly property color modalShadow: isLight ? "#4D2A2145" : "#B3000000"
    readonly property real backdropOpacity: isLight ? 0.30 : (isOled ? 0.16 : 0.42)

    // Borders & hairlines
    // Hairlines are translucent ink/white so they sit on the ambient backdrop instead of
    // drawing a navy/grey stripe across a colorful cover tint.
    readonly property color borderSubtle: isLight ? "#1C17142B" : (isOled ? "#1AFFFFFF" : "#18FFFFFF")
    readonly property color borderStrong: isLight ? "#4717142B" : "#2CFFFFFF"
    readonly property color borderAccent: tintA(isLight ? "#7C3AED" : (isOled ? "#A78BFA" : "#8B5CF6"))
    readonly property color borderGlass: isLight ? "#1A0F0A2A" : "#14FFFFFF"

    // Typography
    readonly property color textPrimary: isLight ? "#17142B" : (isOled ? "#FFFFFF" : "#F5F4FA")
    // Secondary/muted text is the primary ink at reduced opacity rather than a solid grey: over
    // the cover-tinted backdrop a fixed grey can land at the same luminance as the tint (grey on
    // orange), while translucent white/ink always stays lighter/darker than what is behind it.
    readonly property color textSecondary: isLight ? "#B817142B" : "#A8FFFFFF"
    readonly property color textMuted: isLight ? "#8C17142B" : "#78FFFFFF"
    readonly property color textAccent: tintA(isLight ? "#6D28D9" : "#C4B5FD")
    readonly property color textOnAccent: "#FFFFFF"

    // Interactive accent: a gradient between the two cover colors (default: electric violet -> hot pink)
    readonly property color accent: tintA(isLight ? "#7C3AED" : "#8B5CF6")
    // `accent` without the fade, for the window palette: writing an animating colour into
    // `palette` makes Qt re-propagate it through every item on every animation frame.
    readonly property color seedTarget: artworkAccent.length > 0 ? artworkAccent : defaultSeed
    readonly property color accentSettled: tint(seedTarget, defaultSeed, isLight ? "#7C3AED" : "#8B5CF6")
    readonly property color accentAlt: tintB(isLight ? "#DB2777" : "#EC4899")
    readonly property color accentBright: tintA(isLight ? "#6D28D9" : "#A78BFA")
    readonly property color accentSubtle: tintA(isLight ? "#EDE6FD" : (isOled ? "#150F28" : "#211A38"))
    readonly property color accentGlow: withAlpha(accent, isLight ? 0.6 : 0.8)
    readonly property color navSelected: withAlpha(accent, isLight ? 0.12 : 0.15)

    // Format badges
    readonly property color badgeLosslessBg: withAlpha(accent, isLight ? 0.10 : 0.12)
    readonly property color badgeLosslessText: textAccent
    readonly property color badgeFormatBg: isLight ? "#0F0F0A2A" : "#12FFFFFF"
    readonly property color badgeFormatText: textSecondary

    // Status banners
    readonly property color errorBg: isLight ? "#FEF2F2" : (isOled ? "#26080E" : "#3B1820")
    readonly property color errorBorder: isLight ? "#FCA5A5" : "#7F1D1D"
    readonly property color errorText: isLight ? "#991B1B" : "#FECACA"
    readonly property color warningBg: isLight ? "#FFFBEB" : (isOled ? "#241706" : "#3F2B14")
    readonly property color warningBorder: isLight ? "#F59E0B" : "#D97706"
    readonly property color warningText: isLight ? "#B45309" : "#FBBF24"

    // Waveform & EQ visualization
    readonly property color waveformPlayed: tintA(isLight ? "#7C3AED" : "#A78BFA")
    readonly property color waveformPlayedAlt: tintB(isLight ? "#DB2777" : "#F472B6")
    readonly property color waveformUnplayed: isLight ? "#D6D1E6" : (isOled ? "#23222F" : "#2C2B3D")
    readonly property color waveformHover: tintA(isLight ? "#A78BFA" : "#6D5BA8")
    readonly property color waveformPlayhead: isLight ? "#17142B" : "#FFFFFF"
    readonly property color eqGridZero: isLight ? "#9C97B3" : "#3E3C55"
    readonly property color eqGridMinor: isLight ? "#E4E0EF" : (isOled ? "#16151F" : "#1F1F2C")
    readonly property string eqFillActive: "rgba(" + Math.round(accent.r * 255) + ", " + Math.round(accent.g * 255) + ", "
                                           + Math.round(accent.b * 255) + ", " + (isLight ? 0.16 : 0.20) + ")"
    readonly property string eqFillBypassed: isLight ? "rgba(100, 116, 139, 0.14)" : "rgba(156, 163, 175, 0.14)"
    readonly property color focusRing: tintA(isLight ? "#7C3AED" : "#A78BFA")

    // Control palette helpers for Qt Quick Controls
    readonly property color controlButton: isLight ? "#E9E6F3" : (isOled ? "#14141D" : "#1F1F2C")
    readonly property color controlBase: isLight ? "#FFFFFF" : (isOled ? "#0A0A10" : "#12121B")
}
