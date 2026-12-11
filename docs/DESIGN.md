# UI Design Guide (for agents and contributors)

Read this before touching anything in `apps/desktop/qml/` (and follow the same palette/feel in `apps/ios` and `apps/android`). It describes the look and feel we are going for, so every screen keeps feeling like the same app.

## The vibe

**Clean, modern, pretty, playful.** Think of a late-night listening session: a dark, calm canvas where the music's own artwork lights up the room.

- **Clean:** few borders, generous spacing, one clear focal point per area. Remove chrome before adding it.
- **Modern:** soft rounded shapes, glass surfaces, smooth motion. No bevels, no default native-looking button rows.
- **Pretty:** artwork is the hero. Colors come from the album art (blur) plus one vivid accent gradient.
- **Playful:** little moments of delight — buttons that squish when pressed, bouncing equalizer bars on the playing track, a sliding tab highlight, glowing play button. Delight, never noise.

## Signature effects: blur and glow

We like blur and glow. Use them deliberately:

| Effect | Where | How |
| --- | --- | --- |
| Ambient backdrop | Behind the whole window | `AmbientBackdrop.qml` — the current artwork, heavily blurred, faded into `theme.bgWindow`. Falls back to violet/pink accent blobs when nothing is playing. |
| Artwork glow | Sidebar "Now Playing" art card | `NowPlayingCard.qml` — a blurred copy of the art sits behind the art so it glows in its own colors. |
| Accent glow | Primary actions (Play button, selected tab) | `MultiEffect` shadow tinted with `theme.accentGlow`. |
| Glass | Sidebar, transport bar | Translucent `theme.bgGlass*` colors over the backdrop. |
| Frosted panels & rows | Cards, list panes, list rows | Panels use `theme.bgPanel` + `theme.borderGlass`; rows are transparent at rest, `theme.bgHover` on hover, `theme.navSelected` when current/selected. Never put opaque `bgSurface*` slabs over the backdrop. |

Rules:
- Glow belongs to **one or two** things on screen at a time (the art and the play button). If everything glows, nothing does.
- Use `QtQuick.Effects` / `MultiEffect` (Qt 6.5+). Blur small sources (`sourceSize` 64–128 px) for performance.
- OLED theme keeps effects dimmer (`theme.backdropOpacity`), so blacks stay black.
- Users control the strength in Settings → Appearance, saved in `settings.json` (0 = off, default 0.6):
  - **Background blur** → `player.blurStrength` drives `AmbientBackdrop`.
  - **Artwork glow** → `player.glowStrength` drives the halo in `NowPlayingCard`.
  - **Hover glow** → `player.glowHoverStrength` (default 0.7): how much the halo spreads and brightens while the pointer is over the art. At high values a second, brighter glow layer stacks on top.
  Each effect must scale with its setting and turn fully off (`visible: false`) at 0.
- Artwork-driven effects must **crossfade** between songs: use `CrossfadeImage` (keeps the old art until the new one has loaded, then fades it in). `ArtworkImage` takes `fadeDuration` for the same behavior.
- Inside an effect's hidden source item, switch layers with `opacity`, never `visible`: toggling `visible` there doesn't refresh the `MultiEffect`, so the glow silently disappears.

## Color

All colors live in `ThemePalette.qml`. Never hardcode a color in a view — add a token instead.

- **Accent gradient:** `theme.accent` → `theme.accentAlt`. Use for the Play button, active progress, the selected tab, and the slider fill.
- **Accents follow the cover art.** `music_core::extract_artwork_accents` picks the cover's dominant vivid color and a second distinct hue (`player.artworkAccent` / `artworkAccentAlt`). `ThemePalette` re-tints every accent token (`accent*`, `textAccent`, `borderAccent`, `focusRing`, `navSelected`, waveform, badges) with those hues, solving lightness so each token keeps its default luminance, which keeps white-on-accent contrast for any hue. The seeds animate over 700 ms between songs. No artwork or a grayscale cover falls back to electric violet → hot pink. New accent tokens should go through `tintA()` / `tintB()` so they follow the cover too, and a `Canvas` that paints with them must repaint on the token's change signal.
- **Text:** `textPrimary` for titles, `textSecondary` for metadata, `textMuted` for numbers, hints and column headers. `textSecondary`, `textMuted` and the `border*` hairlines are translucent white (dark/OLED) or translucent ink (light), not solid greys, so they keep contrast over the cover-tinted backdrop. Don't replace them with opaque greys.
- **Surfaces:** prefer transparent rows with a `bgHover` highlight over striped or bordered tables.
- Themes: `dark` (default, deep ink), `light`, `oled-black`. Check all three.

## Shape, type and spacing

- Radius: `theme.radiusSm` (6) for chips, `theme.radiusMd` (10) for rows and nav items, `theme.radiusLg` (16) for artwork and cards, fully round for icon buttons and pills.
- Spacing scale: 4 / 8 / 12 / 16 / 24 / 32.
- Type: system font. Page titles 28 bold; section/track titles 13–17 semibold; metadata 12; column headers 10–11, uppercase with letter spacing, muted.
- Numbers (times, track #) use tabular / monospace figures so they don't jitter.

## Icons

Icons are [Lucide](https://lucide.dev/icons) (24 px viewbox, 2 px rounded strokes), drawn by `Glyph.qml` as vector paths with `QtQuick.Shapes`, so they stay crisp at any size and take any color. Do **not** use emoji or Unicode symbols such as ⏮ ▶ ⚙ as icons: they render inconsistently across platforms.

`Glyph` takes app-level names (`play`, `next`, `queue`, …). To add an icon, map a name to a Lucide icon in `ICONS` in `apps/desktop/tools/gen_lucide_icons.py` and rerun it against an unpacked `lucide-static` npm package; it rewrites the generated block in `Glyph.qml`. Transport icons (`play`, `pause`, `stop`, `previous`, `next`) are filled by default; set `filled` to override.

## Components

| Component | Purpose |
| --- | --- |
| `Glyph` | Vector icon by name (`play`, `pause`, `next`, `shuffle`, `queue`, …). |
| `IconButton` | Round icon button with hover, squish on press, `active` state with dot, `primary` gradient + glow variant, and `tonal` resting-chip variant (icon + text pills). |
| `SidebarNavItem` | Sidebar navigation row with icon. |
| `SegmentedTabs` | Pill tab switcher with a sliding gradient highlight. |
| `NowPlayingCard` | Big artwork with glow plus title, artist and album labels (sidebar). |
| `ArtworkImage` | Artwork with real rounded corners and a placeholder. |
| `EqBars` | Tiny animated bars that bounce while music plays. |
| `VolumeControl` | Mute toggle and gradient volume slider. |
| `AmbientBackdrop` | Blurred artwork backdrop behind the window. |
| `CrossfadeImage` | Image that crossfades smoothly when its source changes. |

Prefer these over stock `Button` / `ToolButton`: the default macOS style does not allow restyling, and native button rows clash with the look.

## Motion

- Durations: 120 ms (hover / press), 220 ms (state change), 400 ms+ (backdrop crossfades).
- Easing: `Easing.OutCubic` for most motion; `Easing.OutBack` for playful pops (press release). Sliding highlights (segmented tabs) use `Easing.OutQuart` with no overshoot.
- Press feedback: scale to ~0.92, then spring back.
- Never animate layout during scrolling of large lists.

## Layout (desktop)

```
┌───────────────┬──────────────────────────────────────────┐
│ MusicPlayer   │ (Songs | Albums | Artists)                │
│ ◉ Library     │ ─────────────────────────────────────────  │
│ ○ Playlists   │  # TITLE            ARTIST   ALBUM   FMT T │
│ ○ Search      │  ...                                      │
│ ○ Settings    │                                           │
│               │                                           │
│ ┌───────────┐ │                                           │
│ │  BIG ART  │ │                                           │
│ │  (glow)   │ │                                           │
│ └───────────┘ │                                           │
│ Title         │                                           │
│ Artist        │                                           │
│ Album         │                                           │
├───────────────┴──────────────────────────────────────────┤
│ 0:42 ▁▃▅▇▅▃▁▂▄▆█▆▄▂▁▃▅▇▅▃ (waveform scrubber) ▁▃▅▇▅▃ 3:15 │
│ FLAC · 44.1kHz  1.0×   ⤨  ⏮  (▶)  ⏭  ⟲    ☰  ■  🔈━━━━  │
└──────────────────────────────────────────────────────────┘
```

- The sidebar's bottom is the **Now Playing card**: big square art, then title, artist and album below it.
- The transport bar puts playback controls in the center, track format and speed on the left, and queue and volume on the right.
- No page title header: the selected sidebar / bottom-bar item already names the page. Library counts live in Settings → Library & Files; the Library sub-tab row only shows scan progress while scanning.
- The Equalizer is a sub-page of Settings (also reachable from the sidebar EQ chip and the full-screen player).
- Compact / mobile (`width < 720`) keeps the bottom tab bar and mini player; apply the same tokens and components there.

## Accessibility

Pretty never beats usable:
- Every custom control sets `Accessible.role`, `Accessible.name`, and supports keyboard activation (`activeFocusOnTab`, Space / Return).
- Show a visible focus ring (`theme.focusRing`) on keyboard focus.
- Keep text contrast at WCAG AA or better in all three themes; never put body text directly on top of the blurred art without the fade overlay.
