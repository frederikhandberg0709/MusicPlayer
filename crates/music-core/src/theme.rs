use serde::{Deserialize, Serialize};

/// Application visual theme mode supporting Light, Dark, and OLED Black palettes.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum ThemeMode {
    #[default]
    Dark,
    Light,
    OledBlack,
}

impl ThemeMode {
    /// Returns all supported theme modes in display order.
    pub const fn all() -> [Self; 3] {
        [Self::Dark, Self::Light, Self::OledBlack]
    }

    /// Canonical machine-readable identifier used in QML and persisted settings.
    pub const fn as_key(self) -> &'static str {
        match self {
            Self::Dark => "dark",
            Self::Light => "light",
            Self::OledBlack => "oled-black",
        }
    }

    /// Human-readable label shown in UI controls and accessibility descriptions.
    pub const fn display_name(self) -> &'static str {
        match self {
            Self::Dark => "Dark",
            Self::Light => "Light",
            Self::OledBlack => "OLED Black",
        }
    }

    /// Parses a theme mode from either its canonical key or display label (case-insensitive).
    pub fn parse(value: &str) -> Option<Self> {
        let normalized = value.trim().to_ascii_lowercase();
        match normalized.as_str() {
            "dark" => Some(Self::Dark),
            "light" => Some(Self::Light),
            "oled-black" | "oled_black" | "oled black" | "oled" | "black" => Some(Self::OledBlack),
            _ => None,
        }
    }

    /// Advances to the next theme mode (Dark -> Light -> OLED Black -> Dark).
    pub const fn cycle(self) -> Self {
        match self {
            Self::Dark => Self::Light,
            Self::Light => Self::OledBlack,
            Self::OledBlack => Self::Dark,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_keys_labels_and_cycles_themes() {
        assert_eq!(ThemeMode::default(), ThemeMode::Dark);
        assert_eq!(ThemeMode::parse("dark"), Some(ThemeMode::Dark));
        assert_eq!(ThemeMode::parse("Light"), Some(ThemeMode::Light));
        assert_eq!(ThemeMode::parse("oled-black"), Some(ThemeMode::OledBlack));
        assert_eq!(ThemeMode::parse("OLED Black"), Some(ThemeMode::OledBlack));
        assert_eq!(ThemeMode::parse("unknown"), None);

        assert_eq!(ThemeMode::Dark.cycle(), ThemeMode::Light);
        assert_eq!(ThemeMode::Light.cycle(), ThemeMode::OledBlack);
        assert_eq!(ThemeMode::OledBlack.cycle(), ThemeMode::Dark);
    }

    #[test]
    fn serializes_and_deserializes_theme_mode() {
        for mode in ThemeMode::all() {
            let json = serde_json::to_string(&mode).expect("serialize");
            let parsed: ThemeMode = serde_json::from_str(&json).expect("deserialize");
            assert_eq!(parsed, mode);
            assert_eq!(ThemeMode::parse(mode.as_key()), Some(mode));
            assert_eq!(ThemeMode::parse(mode.display_name()), Some(mode));
        }
    }
}
