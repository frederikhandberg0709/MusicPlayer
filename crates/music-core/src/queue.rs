use std::collections::VecDeque;

use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::track::Track;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
pub enum ShuffleMode {
    #[default]
    Off,
    Random,
    /// Plays every track before repeating and avoids back-to-back tracks by the same artist.
    Smart,
}

/// Manages the active playback sequence and temporary "Up Next" queue.
#[derive(Debug, Default)]
pub struct PlaybackQueue {
    up_next: VecDeque<Uuid>,
    source_order: Vec<Uuid>,
    history: Vec<Uuid>,
    current: Option<Uuid>,
    shuffle: ShuffleMode,
}

impl PlaybackQueue {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn set_shuffle(&mut self, mode: ShuffleMode) {
        self.shuffle = mode;
    }

    pub fn shuffle(&self) -> ShuffleMode {
        self.shuffle
    }

    pub fn current(&self) -> Option<Uuid> {
        self.current
    }

    pub fn set_source_tracks(&mut self, track_ids: Vec<Uuid>) {
        self.source_order = track_ids;
        self.history.clear();
        self.current = self.source_order.first().copied();
        if let Some(id) = self.current {
            self.history.push(id);
        }
    }

    pub fn play_next(&mut self, track_id: Uuid) {
        self.up_next.push_front(track_id);
    }

    pub fn add_to_queue(&mut self, track_id: Uuid) {
        self.up_next.push_back(track_id);
    }

    pub fn up_next(&self) -> &VecDeque<Uuid> {
        &self.up_next
    }

    /// Advances to the next track, prioritizing the dynamic Up Next queue.
    pub fn advance(&mut self, library: &[Track]) -> Option<Uuid> {
        if let Some(queued) = self.up_next.pop_front() {
            self.current = Some(queued);
            self.history.push(queued);
            return self.current;
        }

        if self.source_order.is_empty() {
            self.current = None;
            return None;
        }

        let next_id = match self.shuffle {
            ShuffleMode::Off => {
                let next_idx = self
                    .current
                    .and_then(|cur| self.source_order.iter().position(|id| *id == cur))
                    .map(|idx| idx + 1)
                    .unwrap_or(0);
                self.source_order.get(next_idx).copied()
            }
            ShuffleMode::Random => {
                let unplayed: Vec<Uuid> = self
                    .source_order
                    .iter()
                    .copied()
                    .filter(|id| !self.history.contains(id))
                    .collect();
                unplayed.first().copied()
            }
            ShuffleMode::Smart => self.pick_smart_next(library),
        };

        self.current = next_id;
        if let Some(id) = next_id {
            self.history.push(id);
        }
        next_id
    }

    fn pick_smart_next(&self, library: &[Track]) -> Option<Uuid> {
        let current_artist = self
            .current
            .and_then(|id| library.iter().find(|t| t.id == id))
            .map(|t| t.artist.to_lowercase());

        let unplayed: Vec<Uuid> = self
            .source_order
            .iter()
            .copied()
            .filter(|id| !self.history.contains(id))
            .collect();

        if unplayed.is_empty() {
            return None;
        }

        if let Some(ref last_artist) = current_artist {
            if let Some(different_artist) = unplayed.iter().copied().find(|id| {
                library
                    .iter()
                    .find(|t| t.id == *id)
                    .map(|t| t.artist.to_lowercase() != *last_artist)
                    .unwrap_or(true)
            }) {
                return Some(different_artist);
            }
        }

        unplayed.first().copied()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::track::AudioFormat;

    #[test]
    fn play_next_and_add_to_queue_prioritize_before_source() {
        let t1 = Track::new("a.flac", "A", "Artist 1", "Alb", 180, AudioFormat::Flac);
        let t2 = Track::new("b.flac", "B", "Artist 2", "Alb", 180, AudioFormat::Flac);
        let t3 = Track::new("c.flac", "C", "Artist 3", "Alb", 180, AudioFormat::Flac);
        let lib = vec![t1.clone(), t2.clone(), t3.clone()];

        let mut queue = PlaybackQueue::new();
        queue.set_source_tracks(vec![t1.id, t2.id]);
        queue.add_to_queue(t3.id);
        queue.play_next(t2.id);

        assert_eq!(queue.current(), Some(t1.id));
        assert_eq!(queue.advance(&lib), Some(t2.id));
        assert_eq!(queue.advance(&lib), Some(t3.id));
    }

    #[test]
    fn smart_shuffle_avoids_back_to_back_same_artist() {
        let a1 = Track::new("a1.mp3", "One", "Artist A", "Alb", 180, AudioFormat::Mp3);
        let a2 = Track::new("a2.mp3", "Two", "Artist A", "Alb", 180, AudioFormat::Mp3);
        let b1 = Track::new("b1.mp3", "Three", "Artist B", "Alb", 180, AudioFormat::Mp3);
        let lib = vec![a1.clone(), a2.clone(), b1.clone()];

        let mut queue = PlaybackQueue::new();
        queue.set_shuffle(ShuffleMode::Smart);
        queue.set_source_tracks(vec![a1.id, a2.id, b1.id]);

        assert_eq!(queue.current(), Some(a1.id));
        assert_eq!(queue.advance(&lib), Some(b1.id));
        assert_eq!(queue.advance(&lib), Some(a2.id));
        assert_eq!(queue.advance(&lib), None);
    }
}
