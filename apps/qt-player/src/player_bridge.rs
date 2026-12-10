use std::pin::Pin;

use cxx_qt::CxxQtType;
use cxx_qt_lib::{QList, QString, QVariant};
use music_core::{EqProfile, ShuffleMode};

#[cxx_qt::bridge]
mod ffi {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
        include!("cxx-qt-lib/qvariant.h");
        type QVariant = cxx_qt_lib::QVariant;
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        #[qproperty(bool, playing)]
        #[qproperty(QString, current_title)]
        #[qproperty(QString, current_artist)]
        #[qproperty(QString, active_eq_preset)]
        #[qproperty(f64, playback_speed)]
        #[qproperty(QString, shuffle_mode)]
        type PlayerController = super::PlayerControllerRust;

        #[qinvokable]
        #[cxx_name = "togglePlayback"]
        fn toggle_playback(self: Pin<&mut PlayerController>);

        #[qinvokable]
        #[cxx_name = "eqPresetNames"]
        fn eq_preset_names(self: &PlayerController) -> QVariant;

        #[qinvokable]
        #[cxx_name = "selectEqPreset"]
        fn select_eq_preset(self: Pin<&mut PlayerController>, name: &QString);

        #[qinvokable]
        #[cxx_name = "cycleShuffleMode"]
        fn cycle_shuffle_mode(self: Pin<&mut PlayerController>);
    }
}

pub struct PlayerControllerRust {
    playing: bool,
    current_title: QString,
    current_artist: QString,
    active_eq_preset: QString,
    playback_speed: f64,
    shuffle_mode: QString,
    eq_presets: Vec<EqProfile>,
    shuffle: ShuffleMode,
}

impl Default for PlayerControllerRust {
    fn default() -> Self {
        let eq_presets = EqProfile::built_in_presets();
        let active_eq_preset = eq_presets
            .first()
            .map(|p| QString::from(p.name.as_str()))
            .unwrap_or_else(|| QString::from("Flat"));

        Self {
            playing: false,
            current_title: QString::from("No Track Selected"),
            current_artist: QString::from("Add a music folder to begin"),
            active_eq_preset,
            playback_speed: 1.0,
            shuffle_mode: QString::from("Off"),
            eq_presets,
            shuffle: ShuffleMode::Off,
        }
    }
}

impl ffi::PlayerController {
    fn toggle_playback(mut self: Pin<&mut Self>) {
        let next = !*self.playing();
        self.as_mut().set_playing(next);
    }

    fn eq_preset_names(&self) -> QVariant {
        let list: QList<QVariant> = self
            .eq_presets
            .iter()
            .map(|preset| QVariant::from(&QString::from(preset.name.as_str())))
            .collect();
        QVariant::from(&list)
    }

    fn select_eq_preset(mut self: Pin<&mut Self>, name: &QString) {
        let requested = name.to_string();
        if self.eq_presets.iter().any(|preset| preset.name == requested) {
            self.as_mut().set_active_eq_preset(QString::from(requested.as_str()));
        }
    }

    fn cycle_shuffle_mode(mut self: Pin<&mut Self>) {
        let next_mode = match self.shuffle {
            ShuffleMode::Off => ShuffleMode::Random,
            ShuffleMode::Random => ShuffleMode::Smart,
            ShuffleMode::Smart => ShuffleMode::Off,
        };
        self.as_mut().rust_mut().shuffle = next_mode;
        let label = match next_mode {
            ShuffleMode::Off => "Off",
            ShuffleMode::Random => "Random",
            ShuffleMode::Smart => "Smart",
        };
        self.as_mut().set_shuffle_mode(QString::from(label));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn default_controller_loads_builtin_eq_presets() {
        let state = PlayerControllerRust::default();
        assert!(!state.playing);
        assert_eq!(state.active_eq_preset.to_string(), "Flat");
        assert_eq!(state.eq_presets.len(), 7);
    }
}
