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
    readonly property real backdropOpacity: isLight ? 0.30 : (isOled ? 0.16 : 0.42)

    // Borders & hairlines
    readonly property color borderSubtle: isLight ? "#DEDAEA" : (isOled ? "#1A1A24" : "#22222F")
    readonly property color borderStrong: isLight ? "#B9B3CC" : (isOled ? "#2C2C3A" : "#34344A")
    readonly property color borderAccent: isLight ? "#7C3AED" : (isOled ? "#A78BFA" : "#8B5CF6")
    readonly property color borderGlass: isLight ? "#1A0F0A2A" : "#14FFFFFF"

    // Typography
    readonly property color textPrimary: isLight ? "#17142B" : (isOled ? "#FFFFFF" : "#F5F4FA")
    readonly property color textSecondary: isLight ? "#565170" : (isOled ? "#A6A3B8" : "#A3A1B8")
    readonly property color textMuted: isLight ? "#79749A" : (isOled ? "#74718A" : "#6F6C88")
    readonly property color textAccent: isLight ? "#6D28D9" : (isOled ? "#C4B5FD" : "#C4B5FD")
    readonly property color textOnAccent: "#FFFFFF"

    // Interactive accent: electric violet -> hot pink gradient
    readonly property color accent: isLight ? "#7C3AED" : "#8B5CF6"
    readonly property color accentAlt: isLight ? "#DB2777" : "#EC4899"
    readonly property color accentBright: isLight ? "#6D28D9" : "#A78BFA"
    readonly property color accentSubtle: isLight ? "#EDE6FD" : (isOled ? "#150F28" : "#211A38")
    readonly property color accentGlow: isLight ? "#997C3AED" : "#CC8B5CF6"
    readonly property color navSelected: isLight ? "#1F7C3AED" : "#268B5CF6"

    // Format badges
    readonly property color badgeLosslessBg: isLight ? "#1A7C3AED" : "#1F8B5CF6"
    readonly property color badgeLosslessText: isLight ? "#6D28D9" : "#C4B5FD"
    readonly property color badgeFormatBg: isLight ? "#0F0F0A2A" : "#12FFFFFF"
    readonly property color badgeFormatText: isLight ? "#565170" : "#A3A1B8"

    // Status banners
    readonly property color errorBg: isLight ? "#FEF2F2" : (isOled ? "#26080E" : "#3B1820")
    readonly property color errorBorder: isLight ? "#FCA5A5" : "#7F1D1D"
    readonly property color errorText: isLight ? "#991B1B" : "#FECACA"
    readonly property color warningBg: isLight ? "#FFFBEB" : (isOled ? "#241706" : "#3F2B14")
    readonly property color warningBorder: isLight ? "#F59E0B" : "#D97706"
    readonly property color warningText: isLight ? "#B45309" : "#FBBF24"

    // Waveform & EQ visualization
    readonly property color waveformPlayed: isLight ? "#7C3AED" : "#A78BFA"
    readonly property color waveformPlayedAlt: isLight ? "#DB2777" : "#F472B6"
    readonly property color waveformUnplayed: isLight ? "#D6D1E6" : (isOled ? "#23222F" : "#2C2B3D")
    readonly property color waveformHover: isLight ? "#A78BFA" : "#6D5BA8"
    readonly property color waveformPlayhead: isLight ? "#17142B" : "#FFFFFF"
    readonly property color eqGridZero: isLight ? "#9C97B3" : "#3E3C55"
    readonly property color eqGridMinor: isLight ? "#E4E0EF" : (isOled ? "#16151F" : "#1F1F2C")
    readonly property string eqFillActive: isLight ? "rgba(124, 58, 237, 0.16)" : "rgba(139, 92, 246, 0.20)"
    readonly property string eqFillBypassed: isLight ? "rgba(100, 116, 139, 0.14)" : "rgba(156, 163, 175, 0.14)"
    readonly property color focusRing: isLight ? "#7C3AED" : "#A78BFA"

    // Control palette helpers for Qt Quick Controls
    readonly property color controlButton: isLight ? "#E9E6F3" : (isOled ? "#14141D" : "#1F1F2C")
    readonly property color controlBase: isLight ? "#FFFFFF" : (isOled ? "#0A0A10" : "#12121B")
}
