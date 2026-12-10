use serde::{Deserialize, Serialize};
use thiserror::Error;

/// Standard 10-band graphic equalizer center frequencies (Hz).
pub const TEN_BAND_FREQUENCIES_HZ: [f32; 10] = [
    31.25, 62.5, 125.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0,
];

/// Valid band and preamp gain limits (dB).
pub const EQ_MIN_GAIN_DB: f32 = -12.0;
pub const EQ_MAX_GAIN_DB: f32 = 12.0;

#[derive(Debug, Error, PartialEq, Eq)]
pub enum EqProfileError {
    #[error("EQ profile name cannot be empty")]
    EmptyName,
    #[error("built-in EQ preset '{0}' cannot be modified, renamed, or deleted")]
    BuiltInReadOnly(String),
    #[error("an EQ profile named '{0}' already exists")]
    DuplicateName(String),
    #[error("EQ profile '{0}' was not found")]
    NotFound(String),
}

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
                gain_db: clamp_gain_db(gain_db),
                q_factor: 1.41,
            })
            .collect();

        Self {
            name: name.into(),
            preamp_db: clamp_gain_db(preamp_db),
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

    pub fn built_in_by_name(name: &str) -> Option<Self> {
        let key = name.trim();
        Self::built_in_presets()
            .into_iter()
            .find(|p| p.name.eq_ignore_ascii_case(key))
    }

    pub fn is_built_in_name(name: &str) -> bool {
        Self::built_in_by_name(name).is_some()
    }

    /// Returns a 10-element array of clamped band gains (dB).
    pub fn ten_band_gains(&self) -> [f32; 10] {
        std::array::from_fn(|i| {
            self.bands
                .get(i)
                .map(|b| clamp_gain_db(b.gain_db))
                .unwrap_or(0.0)
        })
    }

    /// Returns a normalized 10-band copy with safe gain/Q bounds.
    pub fn normalized(&self, force_built_in: bool) -> Self {
        let mut bands = Vec::with_capacity(10);
        for (i, default_freq) in TEN_BAND_FREQUENCIES_HZ.into_iter().enumerate() {
            let band = self.bands.get(i);
            let frequency_hz = band
                .map(|b| b.frequency_hz)
                .filter(|f| f.is_finite() && *f > 0.0)
                .unwrap_or(default_freq);
            let gain_db = band.map(|b| clamp_gain_db(b.gain_db)).unwrap_or(0.0);
            let q_factor = band
                .map(|b| b.q_factor)
                .filter(|q| q.is_finite() && *q > 0.0)
                .map(|q| q.clamp(0.1, 12.0))
                .unwrap_or(1.41);
            bands.push(EqBand {
                frequency_hz,
                gain_db,
                q_factor,
            });
        }
        Self {
            name: self.name.trim().to_string(),
            preamp_db: clamp_gain_db(self.preamp_db),
            bands,
            built_in: force_built_in,
        }
    }

    pub fn is_flat(&self) -> bool {
        self.preamp_db.abs() < 1e-4 && self.bands.iter().all(|b| b.gain_db.abs() < 1e-4)
    }
}

/// Manages immutable built-in EQ presets alongside user-editable custom EQ profiles.
#[derive(Debug, Clone, Default)]
pub struct EqProfileBank {
    custom_profiles: Vec<EqProfile>,
}

impl EqProfileBank {
    /// Constructs a bank from persisted custom profiles, sanitizing out any collisions with built-ins.
    pub fn from_custom(custom: Vec<EqProfile>) -> Self {
        let mut bank = Self::default();
        for profile in custom {
            let trimmed = profile.name.trim();
            if trimmed.is_empty()
                || EqProfile::is_built_in_name(trimmed)
                || bank
                    .custom_profiles
                    .iter()
                    .any(|p| p.name.eq_ignore_ascii_case(trimmed))
            {
                continue;
            }
            bank.custom_profiles.push(profile.normalized(false));
        }
        bank
    }

    pub fn custom_profiles(&self) -> &[EqProfile] {
        &self.custom_profiles
    }

    pub fn all_profiles(&self) -> Vec<EqProfile> {
        let mut all = EqProfile::built_in_presets();
        all.extend(self.custom_profiles.iter().cloned());
        all
    }

    pub fn get(&self, name: &str) -> Option<EqProfile> {
        let trimmed = name.trim();
        if let Some(built_in) = EqProfile::built_in_by_name(trimmed) {
            return Some(built_in);
        }
        self.custom_profiles
            .iter()
            .find(|p| p.name.eq_ignore_ascii_case(trimmed))
            .cloned()
    }

    pub fn create_custom(
        &mut self,
        name: &str,
        preamp_db: f32,
        gains_db: [f32; 10],
    ) -> Result<EqProfile, EqProfileError> {
        let trimmed = name.trim();
        if trimmed.is_empty() {
            return Err(EqProfileError::EmptyName);
        }
        if EqProfile::is_built_in_name(trimmed) {
            return Err(EqProfileError::BuiltInReadOnly(trimmed.to_string()));
        }
        if self
            .custom_profiles
            .iter()
            .any(|p| p.name.eq_ignore_ascii_case(trimmed))
        {
            return Err(EqProfileError::DuplicateName(trimmed.to_string()));
        }
        let profile = EqProfile::from_ten_band_gains(trimmed, preamp_db, gains_db, false);
        self.custom_profiles.push(profile.clone());
        Ok(profile)
    }

    pub fn update_custom(
        &mut self,
        name: &str,
        preamp_db: f32,
        gains_db: [f32; 10],
    ) -> Result<EqProfile, EqProfileError> {
        let trimmed = name.trim();
        if EqProfile::is_built_in_name(trimmed) {
            return Err(EqProfileError::BuiltInReadOnly(trimmed.to_string()));
        }
        let Some(existing) = self
            .custom_profiles
            .iter_mut()
            .find(|p| p.name.eq_ignore_ascii_case(trimmed))
        else {
            return Err(EqProfileError::NotFound(trimmed.to_string()));
        };
        let canonical_name = existing.name.clone();
        *existing = EqProfile::from_ten_band_gains(canonical_name, preamp_db, gains_db, false);
        Ok(existing.clone())
    }

    pub fn rename_custom(
        &mut self,
        old_name: &str,
        new_name: &str,
    ) -> Result<EqProfile, EqProfileError> {
        let old_trimmed = old_name.trim();
        let new_trimmed = new_name.trim();
        if new_trimmed.is_empty() {
            return Err(EqProfileError::EmptyName);
        }
        if EqProfile::is_built_in_name(old_trimmed) {
            return Err(EqProfileError::BuiltInReadOnly(old_trimmed.to_string()));
        }
        if EqProfile::is_built_in_name(new_trimmed) {
            return Err(EqProfileError::BuiltInReadOnly(new_trimmed.to_string()));
        }
        let Some(pos) = self
            .custom_profiles
            .iter()
            .position(|p| p.name.eq_ignore_ascii_case(old_trimmed))
        else {
            return Err(EqProfileError::NotFound(old_trimmed.to_string()));
        };
        if self
            .custom_profiles
            .iter()
            .enumerate()
            .any(|(idx, p)| idx != pos && p.name.eq_ignore_ascii_case(new_trimmed))
        {
            return Err(EqProfileError::DuplicateName(new_trimmed.to_string()));
        }
        self.custom_profiles[pos].name = new_trimmed.to_string();
        Ok(self.custom_profiles[pos].clone())
    }

    pub fn delete_custom(&mut self, name: &str) -> Result<(), EqProfileError> {
        let trimmed = name.trim();
        if EqProfile::is_built_in_name(trimmed) {
            return Err(EqProfileError::BuiltInReadOnly(trimmed.to_string()));
        }
        let before = self.custom_profiles.len();
        self.custom_profiles
            .retain(|p| !p.name.eq_ignore_ascii_case(trimmed));
        if self.custom_profiles.len() == before {
            return Err(EqProfileError::NotFound(trimmed.to_string()));
        }
        Ok(())
    }
}

fn clamp_gain_db(val: f32) -> f32 {
    if val.is_finite() {
        val.clamp(EQ_MIN_GAIN_DB, EQ_MAX_GAIN_DB)
    } else {
        0.0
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

    #[test]
    fn profile_bank_manages_custom_profiles_without_touching_builtins() {
        let mut bank = EqProfileBank::default();
        assert_eq!(bank.all_profiles().len(), 7);

        // Built-in presets are immutable.
        assert_eq!(
            bank.create_custom("Rock", 0.0, [1.0; 10]),
            Err(EqProfileError::BuiltInReadOnly("Rock".into()))
        );
        assert_eq!(
            bank.update_custom("Flat", 2.0, [2.0; 10]),
            Err(EqProfileError::BuiltInReadOnly("Flat".into()))
        );
        assert_eq!(
            bank.rename_custom("Vocal", "My Vocal"),
            Err(EqProfileError::BuiltInReadOnly("Vocal".into()))
        );
        assert_eq!(
            bank.delete_custom("Headphones"),
            Err(EqProfileError::BuiltInReadOnly("Headphones".into()))
        );

        // Custom CRUD works cleanly.
        let created = bank
            .create_custom("Late Night", -1.5, [3.0, 2.0, 0.0, 0.0, 0.0, 0.0, 0.0, -1.0, -2.0, -2.5])
            .expect("create custom");
        assert!(!created.built_in);
        assert_eq!(bank.all_profiles().len(), 8);

        let updated = bank
            .update_custom("Late Night", -2.0, [4.0, 3.0, 1.0, 0.0, 0.0, 0.0, 0.0, -1.0, -1.5, -2.0])
            .expect("update custom");
        assert_eq!(updated.preamp_db, -2.0);
        assert_eq!(updated.bands[0].gain_db, 4.0);

        let renamed = bank
            .rename_custom("Late Night", "Studio Midnight")
            .expect("rename custom");
        assert_eq!(renamed.name, "Studio Midnight");
        assert!(bank.get("Late Night").is_none());
        assert!(bank.get("Studio Midnight").is_some());

        bank.delete_custom("Studio Midnight").expect("delete custom");
        assert_eq!(bank.all_profiles().len(), 7);
    }
}
