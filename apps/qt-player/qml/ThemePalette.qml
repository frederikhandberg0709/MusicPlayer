import QtQuick

QtObject {
    id: root

    // Supported values: "dark", "light", "oled-black"
    property string mode: "dark"

    readonly property bool isLight: mode === "light"
    readonly property bool isOled: mode === "oled-black"
    readonly property bool isDark: !isLight && !isOled

    // Window & layout surfaces
    readonly property color bgWindow: isLight ? "#F8FAFC" : (isOled ? "#000000" : "#111216")
    readonly property color bgSidebar: isLight ? "#F1F5F9" : (isOled ? "#000000" : "#171920")
    readonly property color bgSurface: isLight ? "#FFFFFF" : (isOled ? "#090B10" : "#171920")
    readonly property color bgSurfaceAlt: isLight ? "#F8FAFC" : (isOled ? "#050608" : "#15171E")
    readonly property color bgElevated: isLight ? "#E2E8F0" : (isOled ? "#12151E" : "#1E222E")
    readonly property color bgRowHover: isLight ? "#EFF6FF" : (isOled ? "#121622" : "#1A1D26")
    readonly property color bgRowAlt: isLight ? "#F8FAFC" : (isOled ? "#07080C" : "#14161D")
    readonly property color bgRowSelected: isLight ? "#DBEAFE" : (isOled ? "#0E1D38" : "#1E293B")
    readonly property color bgNowPlaying: isLight ? "#FFFFFF" : (isOled ? "#000000" : "#1B1E27")
    readonly property color bgBottomBar: isLight ? "#F1F5F9" : (isOled ? "#000000" : "#14161C")
    readonly property color bgArtwork: isLight ? "#E2E8F0" : (isOled ? "#141720" : "#222634")
    readonly property color bgHeader: isLight ? "#F1F5F9" : (isOled ? "#0B0D14" : "#191C25")
    readonly property color bgOverlay: isLight ? "#F8FAFC" : (isOled ? "#000000" : "#111216")

    // Borders & hairlines
    readonly property color borderSubtle: isLight ? "#CBD5E1" : (isOled ? "#1C202E" : "#262A36")
    readonly property color borderStrong: isLight ? "#94A3B8" : (isOled ? "#2C3347" : "#334155")
    readonly property color borderAccent: isLight ? "#2563EB" : (isOled ? "#60A5FA" : "#3B82F6")

    // Typography
    readonly property color textPrimary: isLight ? "#0F172A" : (isOled ? "#FFFFFF" : "#F9FAFB")
    readonly property color textSecondary: isLight ? "#475569" : (isOled ? "#A1A1AA" : "#9CA3AF")
    readonly property color textMuted: isLight ? "#64748B" : (isOled ? "#71717A" : "#6B7280")
    readonly property color textAccent: isLight ? "#1D4ED8" : (isOled ? "#60A5FA" : "#93C5FD")
    readonly property color textOnAccent: "#FFFFFF"

    // Interactive accent
    readonly property color accent: isLight ? "#2563EB" : (isOled ? "#3B82F6" : "#3B82F6")
    readonly property color accentBright: isLight ? "#1D4ED8" : (isOled ? "#60A5FA" : "#60A5FA")
    readonly property color accentSubtle: isLight ? "#DBEAFE" : (isOled ? "#122645" : "#1E293B")

    // Format badges
    readonly property color badgeLosslessBg: isLight ? "#DBEAFE" : (isOled ? "#0F2547" : "#1E3A5F")
    readonly property color badgeLosslessText: isLight ? "#1D4ED8" : "#60A5FA"
    readonly property color badgeFormatBg: isLight ? "#E2E8F0" : (isOled ? "#151822" : "#232736")
    readonly property color badgeFormatText: isLight ? "#334155" : "#93C5FD"

    // Status banners
    readonly property color errorBg: isLight ? "#FEF2F2" : (isOled ? "#26080E" : "#3B1820")
    readonly property color errorBorder: isLight ? "#FCA5A5" : "#7F1D1D"
    readonly property color errorText: isLight ? "#991B1B" : "#FECACA"
    readonly property color warningBg: isLight ? "#FFFBEB" : (isOled ? "#241706" : "#3F2B14")
    readonly property color warningBorder: isLight ? "#F59E0B" : "#D97706"
    readonly property color warningText: isLight ? "#B45309" : "#FBBF24"

    // Waveform & EQ visualization
    readonly property color waveformPlayed: isLight ? "#2563EB" : "#60A5FA"
    readonly property color waveformUnplayed: isLight ? "#CBD5E1" : (isOled ? "#252A3A" : "#333A4D")
    readonly property color waveformHover: isLight ? "#60A5FA" : "#93C5FD"
    readonly property color waveformPlayhead: isLight ? "#1D4ED8" : "#FFFFFF"
    readonly property color eqGridZero: isLight ? "#94A3B8" : "#3B4256"
    readonly property color eqGridMinor: isLight ? "#E2E8F0" : (isOled ? "#161923" : "#222634")
    readonly property string eqFillActive: isLight ? "rgba(37, 99, 235, 0.16)" : "rgba(59, 130, 246, 0.18)"
    readonly property string eqFillBypassed: isLight ? "rgba(100, 116, 139, 0.14)" : "rgba(156, 163, 175, 0.14)"
    readonly property color focusRing: isLight ? "#2563EB" : "#60A5FA"

    // Control palette helpers for Qt Quick Controls
    readonly property color controlButton: isLight ? "#E2E8F0" : (isOled ? "#141824" : "#232736")
    readonly property color controlBase: isLight ? "#FFFFFF" : (isOled ? "#0B0D14" : "#15171E")
}
