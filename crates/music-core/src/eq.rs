use serde::{Deserialize, Serialize};

/// Standard 10-band graphic equalizer center frequencies (Hz).
pub const TEN_BAND_FREQUENCIES_HZ: [f32; 10] = [
    31.25, 62.5, 125.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0,
];

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct EqBand {
    pub frequency_hz: f32,
    pub gain_db: f32,
    pub q_factor: f32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct EqProfile {
    pub name: String,
    pub preamp_db: f32,
    pub bands: Vec<EqBand>,
    pub built_in: bool,
}

impl EqProfile {
    pub fn from_ten_band_gains(
        name: impl Into<String>,
        preamp_db: f32,
        gains_db: [f32; 10],
        built_in: bool,
    ) -> Self {
        let bands = TEN_BAND_FREQUENCIES_HZ
            .into_iter()
            .zip(gains_db)
            .map(|(frequency_hz, gain_db)| EqBand {
                frequency_hz,
                gain_db: gain_db.clamp(-12.0, 12.0),
                q_factor: 1.41,
            })
            .collect();

        Self {
            name: name.into(),
            preamp_db: preamp_db.clamp(-12.0, 12.0),
            bands,
            built_in,
        }
    }

    pub fn built_in_presets() -> Vec<Self> {
        vec![
            Self::from_ten_band_gains("Flat", 0.0, [0.0; 10], true),
            Self::from_ten_band_gains(
                "Bass Boost",
                -2.0,
                [5.5, 4.5, 3.0, 1.5, 0.0, 0.0, 0.0, 0.5, 1.0, 1.0],
                true,
            ),
            Self::from_ten_band_gains(
                "Acoustic",
                0.0,
                [2.0, 1.5, 1.0, 0.5, 1.0, 1.5, 2.0, 2.5, 2.0, 1.5],
                true,
            ),
            Self::from_ten_band_gains(
                "Rock",
                -1.0,
                [4.0, 3.0, 1.5, 0.0, -1.0, 0.0, 2.0, 3.5, 4.0, 3.0],
                true,
            ),
            Self::from_ten_band_gains(
                "Electronic",
                -1.5,
                [4.5, 4.0, 1.5, 0.0, -1.5, 1.0, 1.5, 2.5, 4.0, 4.5],
                true,
            ),
            Self::from_ten_band_gains(
                "Vocal",
                0.0,
                [-1.5, -1.0, 0.0, 1.5, 3.0, 3.5, 2.5, 1.0, 0.0, -1.0],
                true,
            ),
            Self::from_ten_band_gains(
                "Headphones",
                -0.5,
                [2.5, 2.0, 0.5, -0.5, 0.0, 1.0, 2.0, 2.5, 2.0, 1.5],
                true,
            ),
        ]
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn built_in_presets_include_expected_profiles() {
        let presets = EqProfile::built_in_presets();
        let names: Vec<&str> = presets.iter().map(|p| p.name.as_str()).collect();
        assert_eq!(
            names,
            vec![
                "Flat",
                "Bass Boost",
                "Acoustic",
                "Rock",
                "Electronic",
                "Vocal",
                "Headphones"
            ]
        );
        assert!(presets.iter().all(|p| p.bands.len() == 10 && p.built_in));
    }
}
