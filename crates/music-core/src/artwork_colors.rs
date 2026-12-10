//! Picks two accent colors from album artwork so the UI can tint its controls to match the cover.
//!
//! The result is a raw "seed" pair. The frontend is responsible for adjusting lightness so the
//! colors stay legible on its own surfaces (see `ThemePalette.qml`).

use std::path::Path;

/// An sRGB color with 8 bits per channel.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Rgb(pub u8, pub u8, pub u8);

impl Rgb {
    /// `#RRGGBB`, the form QML parses as a color.
    pub fn to_hex(self) -> String {
        format!("#{:02X}{:02X}{:02X}", self.0, self.1, self.2)
    }

    fn to_hsv(self) -> (f32, f32, f32) {
        let r = f32::from(self.0) / 255.0;
        let g = f32::from(self.1) / 255.0;
        let b = f32::from(self.2) / 255.0;
        let max = r.max(g).max(b);
        let min = r.min(g).min(b);
        let chroma = max - min;
        let hue = if chroma <= f32::EPSILON {
            0.0
        } else if max == r {
            60.0 * ((g - b) / chroma).rem_euclid(6.0)
        } else if max == g {
            60.0 * ((b - r) / chroma + 2.0)
        } else {
            60.0 * ((r - g) / chroma + 4.0)
        };
        let sat = if max <= f32::EPSILON { 0.0 } else { chroma / max };
        (hue, sat, max)
    }

    fn from_hsv(hue: f32, sat: f32, val: f32) -> Self {
        let chroma = val * sat;
        let h = hue.rem_euclid(360.0) / 60.0;
        let x = chroma * (1.0 - (h.rem_euclid(2.0) - 1.0).abs());
        let (r, g, b) = match h as u32 {
            0 => (chroma, x, 0.0),
            1 => (x, chroma, 0.0),
            2 => (0.0, chroma, x),
            3 => (0.0, x, chroma),
            4 => (x, 0.0, chroma),
            _ => (chroma, 0.0, x),
        };
        let m = val - chroma;
        let to_u8 = |c: f32| ((c + m).clamp(0.0, 1.0) * 255.0).round() as u8;
        Self(to_u8(r), to_u8(g), to_u8(b))
    }
}

/// The two colors the UI builds its accent gradient from.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ArtworkAccents {
    /// The cover's most prominent vivid color. Drives solid accents and the gradient start.
    pub primary: Rgb,
    /// A second, clearly different hue from the cover (the gradient end). For single-hue covers
    /// this is the primary with its hue nudged, so gradients still have some movement.
    pub secondary: Rgb,
}

const HUE_BINS: usize = 24; // 15 degrees each
const MIN_CHROMA: f32 = 0.12;
const MIN_VALUE: f32 = 0.15;
/// Below this share of colorful pixels the cover counts as grayscale and gets no accents.
const MIN_COLORFUL_SHARE: f32 = 0.02;
/// Bins this far apart (45 degrees) read as a different color.
const MIN_SECONDARY_BIN_DISTANCE: usize = 3;
/// A secondary hue has to carry at least this much of the primary's weight to be used.
const MIN_SECONDARY_SHARE: f32 = 0.12;
const FALLBACK_HUE_SHIFT: f32 = 30.0;

/// Decodes the image at `path` and picks its accent colors.
/// Returns `None` when the file can't be decoded or the cover has no real color in it.
pub fn extract_artwork_accents(path: &Path) -> Option<ArtworkAccents> {
    let image = image::open(path).ok()?.thumbnail(64, 64).to_rgb8();
    accents_from_pixels(image.pixels().map(|p| Rgb(p[0], p[1], p[2])))
}

/// Picks accent colors from raw pixels. Vivid pixels count for more than muted ones, so a
/// saturated subject wins over a larger washed-out background.
pub fn accents_from_pixels(pixels: impl IntoIterator<Item = Rgb>) -> Option<ArtworkAccents> {
    #[derive(Clone, Copy, Default)]
    struct Bin {
        weight: f32,
        r: f32,
        g: f32,
        b: f32,
        colorful: u32,
    }

    let mut bins = [Bin::default(); HUE_BINS];
    let mut total = 0u32;
    for px in pixels {
        total += 1;
        let (hue, sat, val) = px.to_hsv();
        let chroma = sat * val;
        if chroma < MIN_CHROMA || val < MIN_VALUE {
            continue;
        }
        let weight = chroma * chroma;
        let bin = &mut bins[(hue / (360.0 / HUE_BINS as f32)) as usize % HUE_BINS];
        bin.weight += weight;
        bin.r += f32::from(px.0) * weight;
        bin.g += f32::from(px.1) * weight;
        bin.b += f32::from(px.2) * weight;
        bin.colorful += 1;
    }

    let colorful: u32 = bins.iter().map(|b| b.colorful).sum();
    if total == 0 || (colorful as f32) < total as f32 * MIN_COLORFUL_SHARE {
        return None;
    }

    // Blend each bin with its neighbors so a hue that straddles a bin edge isn't split in two.
    let around = |i: usize| [(i + HUE_BINS - 1) % HUE_BINS, i, (i + 1) % HUE_BINS];
    let score = |i: usize| -> f32 {
        let [prev, mid, next] = around(i);
        bins[mid].weight + 0.5 * (bins[prev].weight + bins[next].weight)
    };
    let mean_color = |i: usize| -> Rgb {
        let (mut w, mut r, mut g, mut b) = (0.0, 0.0, 0.0, 0.0);
        for j in around(i) {
            w += bins[j].weight;
            r += bins[j].r;
            g += bins[j].g;
            b += bins[j].b;
        }
        Rgb((r / w).round() as u8, (g / w).round() as u8, (b / w).round() as u8)
    };
    let bin_distance = |a: usize, b: usize| {
        let d = a.abs_diff(b);
        d.min(HUE_BINS - d)
    };

    let primary_bin = (0..HUE_BINS).max_by(|&a, &b| score(a).total_cmp(&score(b)))?;
    let primary_score = score(primary_bin);
    let primary = mean_color(primary_bin);

    let secondary = (0..HUE_BINS)
        .filter(|&i| bin_distance(i, primary_bin) >= MIN_SECONDARY_BIN_DISTANCE)
        .filter(|&i| bins[i].weight > 0.0 && score(i) >= primary_score * MIN_SECONDARY_SHARE)
        .max_by(|&a, &b| score(a).total_cmp(&score(b)))
        .map(mean_color)
        .unwrap_or_else(|| {
            let (hue, sat, val) = primary.to_hsv();
            Rgb::from_hsv(hue + FALLBACK_HUE_SHIFT, sat, val)
        });

    Some(ArtworkAccents { primary, secondary })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hue(c: Rgb) -> f32 {
        c.to_hsv().0
    }

    fn fill(color: Rgb, count: usize) -> impl Iterator<Item = Rgb> {
        std::iter::repeat(color).take(count)
    }

    #[test]
    fn grayscale_cover_has_no_accents() {
        let pixels = fill(Rgb(20, 20, 20), 500)
            .chain(fill(Rgb(128, 128, 128), 500))
            .chain(fill(Rgb(240, 240, 240), 500));
        assert_eq!(accents_from_pixels(pixels), None);
        assert_eq!(accents_from_pixels(std::iter::empty()), None);
    }

    #[test]
    fn picks_dominant_vivid_color_and_a_distinct_second_hue() {
        let pixels = fill(Rgb(10, 10, 12), 400)
            .chain(fill(Rgb(30, 90, 230), 300)) // blue
            .chain(fill(Rgb(240, 120, 20), 120)); // orange
        let accents = accents_from_pixels(pixels).expect("colorful cover");
        assert_eq!(accents.primary, Rgb(30, 90, 230));
        assert_eq!(accents.secondary, Rgb(240, 120, 20));
    }

    #[test]
    fn vivid_subject_beats_larger_muted_background() {
        let pixels = fill(Rgb(120, 140, 120), 600) // dull sage
            .chain(fill(Rgb(230, 30, 60), 150)); // vivid red
        let accents = accents_from_pixels(pixels).expect("colorful cover");
        assert_eq!(accents.primary, Rgb(230, 30, 60));
    }

    #[test]
    fn single_hue_cover_gets_a_shifted_secondary() {
        let accents = accents_from_pixels(fill(Rgb(40, 200, 120), 100)).expect("colorful cover");
        assert_eq!(accents.primary, Rgb(40, 200, 120));
        let shift = (hue(accents.secondary) - hue(accents.primary)).rem_euclid(360.0);
        assert!((shift - FALLBACK_HUE_SHIFT).abs() < 2.0, "shift was {shift}");
    }

    #[test]
    fn tiny_accent_is_ignored_as_secondary() {
        let pixels = fill(Rgb(200, 40, 200), 1000).chain(fill(Rgb(40, 200, 40), 5));
        let accents = accents_from_pixels(pixels).expect("colorful cover");
        let shift = (hue(accents.secondary) - hue(accents.primary)).rem_euclid(360.0);
        assert!((shift - FALLBACK_HUE_SHIFT).abs() < 2.0, "shift was {shift}");
    }

    #[test]
    fn hex_formatting() {
        assert_eq!(Rgb(0x8B, 0x5C, 0xF6).to_hex(), "#8B5CF6");
    }
}
