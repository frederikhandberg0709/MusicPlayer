use std::collections::{HashMap, HashSet, VecDeque};

use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::track::Track;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
pub enum ShuffleMode {
    #[default]
    Off,
    /// True randomized Fisher-Yates shuffle across the active source.
    Random,
    /// Plays every track before repeating and avoids back-to-back tracks by the same artist.
    Smart,
}

/// The two editable parts of the queue panel: the user's Up Next queue and the
/// tracks that follow from the active source.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum QueueSection {
    UpNext,
    Upcoming,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
pub enum RepeatMode {
    #[default]
    Off,
    /// Loops the entire queue/source indefinitely.
    All,
    /// Repeats the current track when playback finishes naturally.
    One,
}

/// Fast, self-contained SplitMix64 PRNG (seeded from OS entropy via UUIDv4, or a fixed seed in tests).
#[derive(Debug, Clone)]
struct FastRng {
    state: u64,
}

impl FastRng {
    fn from_entropy() -> Self {
        let bits = Uuid::new_v4().as_u128();
        let seed = (bits as u64) ^ ((bits >> 64) as u64);
        Self::from_seed(seed)
    }

    fn from_seed(seed: u64) -> Self {
        Self {
            state: if seed == 0 {
                0x9E37_79B9_7F4A_7C15
            } else {
                seed
            },
        }
    }

    fn next_u64(&mut self) -> u64 {
        self.state = self.state.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.state;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    fn gen_range(&mut self, upper_exclusive: usize) -> usize {
        if upper_exclusive <= 1 {
            return 0;
        }
        (self.next_u64() as usize) % upper_exclusive
    }

    fn shuffle_slice<T>(&mut self, slice: &mut [T]) {
        for i in (1..slice.len()).rev() {
            let j = self.gen_range(i + 1);
            slice.swap(i, j);
        }
    }
}

/// Manages the active playback sequence, history, repeat/shuffle modes, and interactive Up Next queue.
#[derive(Debug)]
pub struct PlaybackQueue {
    up_next: VecDeque<Uuid>,
    source_order: Vec<Uuid>,
    upcoming_deck: VecDeque<Uuid>,
    /// Set once the user rearranges the upcoming source tracks: `upcoming_deck` then holds
    /// the exact order to play (in every shuffle mode) until it runs out.
    manual_upcoming: bool,
    played_in_cycle: HashSet<Uuid>,
    history: Vec<Uuid>,
    history_index: Option<usize>,
    current: Option<Uuid>,
    shuffle: ShuffleMode,
    repeat: RepeatMode,
    rng: FastRng,
}

impl Default for PlaybackQueue {
    fn default() -> Self {
        Self::new()
    }
}

impl PlaybackQueue {
    pub fn new() -> Self {
        Self::with_rng(FastRng::from_entropy())
    }

    /// Creates a deterministic queue using a fixed PRNG seed (ideal for reproducible tests).
    pub fn with_seed(seed: u64) -> Self {
        Self::with_rng(FastRng::from_seed(seed))
    }

    fn with_rng(rng: FastRng) -> Self {
        Self {
            up_next: VecDeque::new(),
            source_order: Vec::new(),
            upcoming_deck: VecDeque::new(),
            manual_upcoming: false,
            played_in_cycle: HashSet::new(),
            history: Vec::new(),
            history_index: None,
            current: None,
            shuffle: ShuffleMode::Off,
            repeat: RepeatMode::Off,
            rng,
        }
    }

    pub fn set_shuffle(&mut self, mode: ShuffleMode) {
        if self.shuffle != mode {
            self.shuffle = mode;
            self.upcoming_deck.clear();
            self.manual_upcoming = false;
            // Truncate any stale forward history from the previous shuffle mode.
            self.truncate_forward_history();
            self.played_in_cycle.clear();
            if let Some(cur) = self.current {
                self.played_in_cycle.insert(cur);
            }
        }
    }

    pub fn shuffle(&self) -> ShuffleMode {
        self.shuffle
    }

    pub fn set_repeat(&mut self, mode: RepeatMode) {
        self.repeat = mode;
    }

    pub fn repeat(&self) -> RepeatMode {
        self.repeat
    }

    pub fn current(&self) -> Option<Uuid> {
        self.current
    }

    pub fn source_tracks(&self) -> &[Uuid] {
        &self.source_order
    }

    pub fn history(&self) -> &[Uuid] {
        &self.history
    }

    /// Replaces the active playback source and starts at the first track (index 0).
    pub fn set_source_tracks(&mut self, track_ids: Vec<Uuid>) {
        self.set_source_tracks_at(track_ids, 0);
    }

    /// Replaces the active playback source and starts at `start_index`.
    pub fn set_source_tracks_at(&mut self, track_ids: Vec<Uuid>, start_index: usize) {
        self.source_order = track_ids;
        self.upcoming_deck.clear();
        self.manual_upcoming = false;
        self.played_in_cycle.clear();
        self.history.clear();
        self.history_index = None;

        let chosen = if self.source_order.is_empty() {
            None
        } else {
            let clamped = start_index.min(self.source_order.len() - 1);
            Some(self.source_order[clamped])
        };

        self.current = chosen;
        if let Some(id) = chosen {
            self.history.push(id);
            self.history_index = Some(0);
            self.played_in_cycle.insert(id);
        }
    }

    /// Sets the currently playing track directly without discarding the existing source/Up Next queue.
    pub fn set_current_track(&mut self, track_id: Uuid) {
        self.push_history(track_id);
        self.played_in_cycle.insert(track_id);
    }

    pub fn play_next(&mut self, track_id: Uuid) {
        self.up_next.push_front(track_id);
    }

    pub fn add_to_queue(&mut self, track_id: Uuid) {
        self.up_next.push_back(track_id);
    }

    pub fn remove_from_queue(&mut self, index: usize) -> Option<Uuid> {
        self.up_next.remove(index)
    }

    pub fn reorder_queue(&mut self, from_index: usize, to_index: usize) -> bool {
        if from_index >= self.up_next.len() || to_index >= self.up_next.len() {
            return false;
        }
        if from_index == to_index {
            return true;
        }
        if let Some(item) = self.up_next.remove(from_index) {
            self.up_next.insert(to_index, item);
            true
        } else {
            false
        }
    }

    pub fn clear_queue(&mut self) {
        self.up_next.clear();
    }

    /// Moves one track within or between Up Next and the upcoming source tracks.
    /// `from_index` indexes the `from` section; `to_index` is the position the track takes
    /// in the `to` section once it has been removed from where it was. Upcoming indices are
    /// those of `preview_upcoming`. Rearranging the upcoming tracks freezes their order, so
    /// playback follows it exactly from then on.
    pub fn move_item(
        &mut self,
        library: &[Track],
        from: QueueSection,
        from_index: usize,
        to: QueueSection,
        to_index: usize,
    ) -> bool {
        match (from, to) {
            (QueueSection::UpNext, QueueSection::UpNext) => {
                self.reorder_queue(from_index, to_index)
            }
            (QueueSection::UpNext, QueueSection::Upcoming) => {
                let Some(id) = self.up_next.remove(from_index) else {
                    return false;
                };
                self.materialize_upcoming(library);
                let at = to_index.min(self.upcoming_deck.len());
                self.upcoming_deck.insert(at, id);
                true
            }
            (QueueSection::Upcoming, QueueSection::UpNext) => {
                self.materialize_upcoming(library);
                let Some(id) = self.upcoming_deck.remove(from_index) else {
                    return false;
                };
                // It plays from Up Next now; don't let a fresh shuffle deck deal it again.
                self.played_in_cycle.insert(id);
                let at = to_index.min(self.up_next.len());
                self.up_next.insert(at, id);
                true
            }
            (QueueSection::Upcoming, QueueSection::Upcoming) => {
                self.materialize_upcoming(library);
                if from_index >= self.upcoming_deck.len() || to_index >= self.upcoming_deck.len() {
                    return false;
                }
                if let Some(id) = self.upcoming_deck.remove(from_index) {
                    self.upcoming_deck.insert(to_index, id);
                }
                true
            }
        }
    }

    /// Freezes the upcoming preview (forward history included) into `upcoming_deck`, so
    /// the exact order the user sees can be edited and is what plays.
    fn materialize_upcoming(&mut self, library: &[Track]) {
        let order = self.preview_upcoming(library, usize::MAX);
        self.truncate_forward_history();
        self.upcoming_deck = order.into();
        self.manual_upcoming = true;
    }

    /// Removes the item at `index` in Up Next and makes it the current track immediately.
    pub fn jump_to_queue_index(&mut self, index: usize) -> Option<Uuid> {
        let track_id = self.up_next.remove(index)?;
        self.push_history(track_id);
        Some(track_id)
    }

    pub fn up_next(&self) -> &VecDeque<Uuid> {
        &self.up_next
    }

    fn previous_source_track(&self) -> Option<Uuid> {
        if self.shuffle != ShuffleMode::Off || self.source_order.is_empty() {
            return None;
        }
        let cur_pos = self
            .current
            .and_then(|cur| self.source_order.iter().position(|id| *id == cur));
        match cur_pos {
            Some(pos) if pos > 0 => Some(self.source_order[pos - 1]),
            Some(0) | None if self.repeat == RepeatMode::All && self.source_order.len() > 1 => {
                self.source_order.last().copied()
            }
            _ => None,
        }
    }

    pub fn can_go_previous(&self) -> bool {
        self.peek_previous().is_some()
    }

    pub fn can_go_next(&self) -> bool {
        if !self.up_next.is_empty() {
            return true;
        }
        if let Some(idx) = self.history_index {
            if idx + 1 < self.history.len() {
                return true;
            }
        }
        if self.manual_upcoming {
            if !self.upcoming_deck.is_empty() {
                return true;
            }
            // An arranged order that ran out ends playback unless it wraps (see advance_inner).
            if self.shuffle == ShuffleMode::Off {
                return self.repeat != RepeatMode::Off && !self.source_order.is_empty();
            }
        }
        if self.source_order.is_empty() {
            return false;
        }
        if self.repeat != RepeatMode::Off {
            return true;
        }
        match self.shuffle {
            ShuffleMode::Off => self
                .current
                .and_then(|cur| self.source_order.iter().position(|id| *id == cur))
                .map(|idx| idx + 1 < self.source_order.len())
                .unwrap_or(!self.source_order.is_empty()),
            ShuffleMode::Random | ShuffleMode::Smart => {
                !self.upcoming_deck.is_empty()
                    || self
                        .source_order
                        .iter()
                        .any(|id| !self.played_in_cycle.contains(id))
            }
        }
    }

    /// The track `previous()` would move to, without moving.
    pub fn peek_previous(&self) -> Option<Uuid> {
        if let Some(idx) = self.history_index {
            if idx > 0 {
                return self.history.get(idx - 1).copied();
            }
        }
        self.previous_source_track()
    }

    /// Navigates backward through playback history, falling back to earlier tracks in the
    /// active source list when shuffle is off.
    pub fn previous(&mut self) -> Option<Uuid> {
        if let Some(idx) = self.history_index {
            if idx > 0 {
                let prev_idx = idx - 1;
                self.history_index = Some(prev_idx);
                self.current = self.history.get(prev_idx).copied();
                return self.current;
            }
        }

        if let Some(prev_id) = self.previous_source_track() {
            self.history.insert(0, prev_id);
            self.history_index = Some(0);
            self.current = Some(prev_id);
            self.played_in_cycle.insert(prev_id);
            return self.current;
        }

        None
    }

    /// Advances naturally when a track finishes playing (respects `RepeatMode::One`).
    pub fn advance(&mut self, library: &[Track]) -> Option<Uuid> {
        if self.repeat == RepeatMode::One && self.current.is_some() {
            return self.current;
        }
        self.advance_inner(library, false)
    }

    /// Explicitly skips to the next track (UI "Next" button — advances past `RepeatMode::One`).
    pub fn skip_next(&mut self, library: &[Track]) -> Option<Uuid> {
        self.advance_inner(library, true)
    }

    fn advance_inner(&mut self, library: &[Track], manual_skip: bool) -> Option<Uuid> {
        // 1. Dynamic Up Next queue always takes top priority.
        if let Some(queued) = self.up_next.pop_front() {
            self.push_history(queued);
            return self.current;
        }

        // 2. If user stepped backward via `previous()`, step forward along the existing history.
        if let Some(idx) = self.history_index {
            if idx + 1 < self.history.len() {
                let next_idx = idx + 1;
                self.history_index = Some(next_idx);
                self.current = self.history.get(next_idx).copied();
                return self.current;
            }
        }

        let allow_wrap = self.repeat == RepeatMode::All
            || (manual_skip && self.repeat == RepeatMode::One);

        // 3. A user-arranged upcoming order plays exactly as shown.
        if self.manual_upcoming {
            if let Some(id) = self.upcoming_deck.pop_front() {
                self.played_in_cycle.insert(id);
                self.push_history(id);
                return Some(id);
            }
            // It has run out: carry on as if the source had reached its end.
            self.manual_upcoming = false;
            if self.shuffle == ShuffleMode::Off {
                let next_id = if allow_wrap {
                    self.source_order.first().copied()
                } else {
                    None
                };
                match next_id {
                    Some(id) => {
                        self.played_in_cycle.insert(id);
                        self.push_history(id);
                    }
                    None => self.current = None,
                }
                return next_id;
            }
        }

        if self.source_order.is_empty() {
            self.current = None;
            return None;
        }

        let next_id = match self.shuffle {
            ShuffleMode::Off => {
                let cur_pos = self
                    .current
                    .and_then(|cur| self.source_order.iter().position(|id| *id == cur));
                match cur_pos {
                    Some(idx) if idx + 1 < self.source_order.len() => {
                        Some(self.source_order[idx + 1])
                    }
                    Some(_) if allow_wrap => self.source_order.first().copied(),
                    Some(_) => None,
                    None => self.source_order.first().copied(),
                }
            }
            ShuffleMode::Random | ShuffleMode::Smart => {
                self.ensure_upcoming_deck(library, allow_wrap);
                self.upcoming_deck.pop_front()
            }
        };

        if let Some(id) = next_id {
            self.played_in_cycle.insert(id);
            self.push_history(id);
        } else {
            self.current = None;
        }
        next_id
    }

    /// Returns a preview of upcoming source tracks (after `up_next`), generating the current
    /// shuffle deck if needed so the preview matches the exact playback order.
    pub fn preview_upcoming(&mut self, library: &[Track], limit: usize) -> Vec<Uuid> {
        if limit == 0 || (self.source_order.is_empty() && !self.manual_upcoming) {
            return Vec::new();
        }

        let mut preview = Vec::new();

        // Include any forward history tracks first.
        if let Some(idx) = self.history_index {
            for &id in self.history.iter().skip(idx + 1) {
                if preview.len() >= limit {
                    return preview;
                }
                preview.push(id);
            }
        }

        if self.manual_upcoming {
            preview.extend(self.upcoming_deck.iter().take(limit - preview.len()));
            return preview;
        }

        match self.shuffle {
            ShuffleMode::Off => {
                // Continue source preview after any forward history entries already added above.
                let anchor = self.history.last().copied().or(self.current);
                let start_idx = anchor
                    .and_then(|cur| self.source_order.iter().position(|id| *id == cur))
                    .map(|idx| idx + 1)
                    .unwrap_or(0);
                for &id in self.source_order.iter().skip(start_idx) {
                    if preview.len() >= limit {
                        break;
                    }
                    preview.push(id);
                }
                if self.repeat == RepeatMode::All && preview.len() < limit {
                    for &id in self.source_order.iter().take(start_idx) {
                        if preview.len() >= limit {
                            break;
                        }
                        preview.push(id);
                    }
                }
            }
            ShuffleMode::Random | ShuffleMode::Smart => {
                self.ensure_upcoming_deck(library, self.repeat == RepeatMode::All);
                for &id in &self.upcoming_deck {
                    if preview.len() >= limit {
                        break;
                    }
                    preview.push(id);
                }
            }
        }

        preview
    }

    fn ensure_upcoming_deck(&mut self, library: &[Track], allow_wrap: bool) {
        if !self.upcoming_deck.is_empty() || self.source_order.is_empty() {
            return;
        }

        let mut unplayed: Vec<Uuid> = self
            .source_order
            .iter()
            .copied()
            .filter(|id| !self.played_in_cycle.contains(id))
            .collect();

        let wrapped = if unplayed.is_empty() {
            if !allow_wrap {
                return;
            }
            self.played_in_cycle.clear();
            unplayed = self.source_order.clone();
            true
        } else {
            false
        };

        let ordered = match self.shuffle {
            ShuffleMode::Random => {
                self.rng.shuffle_slice(&mut unplayed);
                if wrapped && unplayed.len() > 1 && Some(unplayed[0]) == self.current {
                    let swap_idx = 1 + self.rng.gen_range(unplayed.len() - 1);
                    unplayed.swap(0, swap_idx);
                }
                unplayed
            }
            ShuffleMode::Smart => self.build_smart_sequence(unplayed, library),
            ShuffleMode::Off => unplayed,
        };

        self.upcoming_deck.extend(ordered);
    }

    /// Constructs a weighted, randomized sequence of `unplayed` tracks that avoids
    /// back-to-back tracks by the same artist whenever mathematically possible.
    fn build_smart_sequence(&mut self, unplayed: Vec<Uuid>, library: &[Track]) -> Vec<Uuid> {
        let artist_map: HashMap<Uuid, String> = library
            .iter()
            .map(|t| (t.id, t.artist.trim().to_lowercase()))
            .collect();

        let mut last_artist = self
            .current
            .and_then(|id| artist_map.get(&id).cloned())
            .filter(|a| !a.is_empty());

        // Group unplayed track IDs by normalized artist and randomize within each artist bucket.
        let mut buckets: HashMap<String, Vec<Uuid>> = HashMap::new();
        for id in unplayed {
            let artist_key = artist_map
                .get(&id)
                .cloned()
                .unwrap_or_default();
            buckets.entry(artist_key).or_default().push(id);
        }
        for tracks in buckets.values_mut() {
            self.rng.shuffle_slice(tracks);
        }

        let mut remaining_total: usize = buckets.values().map(Vec::len).sum();
        let mut result = Vec::with_capacity(remaining_total);

        while remaining_total > 0 {
            let mut eligible: Vec<(&String, usize)> = buckets
                .iter()
                .filter(|(artist, list)| {
                    !list.is_empty()
                        && match last_artist.as_deref() {
                            Some(prev) if !artist.is_empty() => artist.as_str() != prev,
                            _ => true,
                        }
                })
                .map(|(artist, list)| (artist, list.len()))
                .collect();

            if eligible.is_empty() {
                eligible = buckets
                    .iter()
                    .filter(|(_, list)| !list.is_empty())
                    .map(|(artist, list)| (artist, list.len()))
                    .collect();
            }

            // Sort deterministically before RNG selection so tests with fixed seeds are reproducible.
            eligible.sort_by(|a, b| a.0.cmp(b.0));

            let max_count = eligible.iter().map(|(_, c)| *c).max().unwrap_or(0);
            let critical_threshold = remaining_total.div_ceil(2);

            let chosen_artist = if max_count >= critical_threshold {
                // Must pick from an artist at the pigeonhole boundary to prevent forced end collisions.
                let critical: Vec<&String> = eligible
                    .iter()
                    .filter(|(_, c)| *c == max_count)
                    .map(|(a, _)| *a)
                    .collect();
                let pick = self.rng.gen_range(critical.len());
                critical[pick].clone()
            } else {
                // Weighted random pick proportional to remaining tracks per artist.
                let total_weight: usize = eligible.iter().map(|(_, c)| *c).sum();
                let mut roll = self.rng.gen_range(total_weight);
                let mut picked = eligible[0].0.clone();
                for (artist, weight) in &eligible {
                    if roll < *weight {
                        picked = (*artist).clone();
                        break;
                    }
                    roll -= *weight;
                }
                picked
            };

            if let Some(bucket) = buckets.get_mut(&chosen_artist) {
                if let Some(track_id) = bucket.pop() {
                    result.push(track_id);
                    remaining_total -= 1;
                    last_artist = if chosen_artist.is_empty() {
                        None
                    } else {
                        Some(chosen_artist)
                    };
                }
            }
        }

        result
    }

    fn truncate_forward_history(&mut self) {
        if let Some(idx) = self.history_index {
            if idx + 1 < self.history.len() {
                self.history.truncate(idx + 1);
            }
        }
    }

    fn push_history(&mut self, track_id: Uuid) {
        self.truncate_forward_history();
        self.history.push(track_id);
        self.history_index = Some(self.history.len() - 1);
        self.current = Some(track_id);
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

        let mut queue = PlaybackQueue::with_seed(42);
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

        let mut queue = PlaybackQueue::with_seed(7);
        queue.set_shuffle(ShuffleMode::Smart);
        queue.set_source_tracks(vec![a1.id, a2.id, b1.id]);

        assert_eq!(queue.current(), Some(a1.id));
        assert_eq!(queue.advance(&lib), Some(b1.id));
        assert_eq!(queue.advance(&lib), Some(a2.id));
        assert_eq!(queue.advance(&lib), None);
    }

    #[test]
    fn repeat_modes_and_previous_next_history_work() {
        let t1 = Track::new("1.flac", "One", "A", "Alb", 180, AudioFormat::Flac);
        let t2 = Track::new("2.flac", "Two", "B", "Alb", 180, AudioFormat::Flac);
        let t3 = Track::new("3.flac", "Three", "C", "Alb", 180, AudioFormat::Flac);
        let lib = vec![t1.clone(), t2.clone(), t3.clone()];

        let mut queue = PlaybackQueue::with_seed(1);
        queue.set_source_tracks(vec![t1.id, t2.id, t3.id]);

        // Repeat One repeats current on natural advance, skips on manual skip_next.
        queue.set_repeat(RepeatMode::One);
        assert_eq!(queue.advance(&lib), Some(t1.id));
        assert_eq!(queue.skip_next(&lib), Some(t2.id));
        assert_eq!(queue.advance(&lib), Some(t2.id));

        // Previous returns to t1, then next returns to t2.
        assert_eq!(queue.previous(), Some(t1.id));
        assert_eq!(queue.skip_next(&lib), Some(t2.id));

        // Repeat All wraps from end back to start.
        queue.set_repeat(RepeatMode::All);
        assert_eq!(queue.advance(&lib), Some(t3.id));
        assert_eq!(queue.advance(&lib), Some(t1.id));
    }

    #[test]
    fn peek_previous_matches_previous_without_moving() {
        let t1 = Track::new("1.flac", "One", "A", "Alb", 180, AudioFormat::Flac);
        let t2 = Track::new("2.flac", "Two", "B", "Alb", 180, AudioFormat::Flac);
        let t3 = Track::new("3.flac", "Three", "C", "Alb", 180, AudioFormat::Flac);
        let lib = vec![t1.clone(), t2.clone(), t3.clone()];

        let mut queue = PlaybackQueue::with_seed(1);
        queue.set_source_tracks(vec![t1.id, t2.id, t3.id]);
        assert_eq!(queue.peek_previous(), None);

        queue.skip_next(&lib);
        assert_eq!(queue.peek_previous(), Some(t1.id));
        assert_eq!(queue.current(), Some(t2.id));
        assert_eq!(queue.previous(), Some(t1.id));

        // At the start of history, Repeat All wraps to the last source track.
        queue.set_repeat(RepeatMode::All);
        assert_eq!(queue.peek_previous(), Some(t3.id));
        assert_eq!(queue.previous(), Some(t3.id));
    }

    #[test]
    fn previous_navigates_above_when_starting_mid_list() {
        let t1 = Track::new("1.flac", "One", "A", "Alb", 180, AudioFormat::Flac);
        let t2 = Track::new("2.flac", "Two", "B", "Alb", 180, AudioFormat::Flac);
        let t3 = Track::new("3.flac", "Three", "C", "Alb", 180, AudioFormat::Flac);
        let t4 = Track::new("4.flac", "Four", "D", "Alb", 180, AudioFormat::Flac);
        let lib = vec![t1.clone(), t2.clone(), t3.clone(), t4.clone()];

        let mut queue = PlaybackQueue::with_seed(1);
        queue.set_source_tracks_at(vec![t1.id, t2.id, t3.id, t4.id], 2);
        assert_eq!(queue.current(), Some(t3.id));
        assert!(queue.can_go_previous());
        assert_eq!(queue.peek_previous(), Some(t2.id));

        // Stepping back moves to the song above in the list, and upcoming preview keeps t3 once.
        assert_eq!(queue.previous(), Some(t2.id));
        assert_eq!(queue.preview_upcoming(&lib, 5), vec![t3.id, t4.id]);
        assert_eq!(queue.peek_previous(), Some(t1.id));

        assert_eq!(queue.previous(), Some(t1.id));
        assert_eq!(queue.preview_upcoming(&lib, 5), vec![t2.id, t3.id, t4.id]);
        assert!(!queue.can_go_previous());
        assert_eq!(queue.peek_previous(), None);
        assert_eq!(queue.previous(), None);

        // Moving forward steps back through t2 -> t3 -> t4 cleanly.
        assert_eq!(queue.skip_next(&lib), Some(t2.id));
        assert_eq!(queue.skip_next(&lib), Some(t3.id));
        assert_eq!(queue.skip_next(&lib), Some(t4.id));
        assert_eq!(queue.skip_next(&lib), None);
    }

    #[test]
    fn true_random_shuffle_randomizes_order_across_seeds() {
        let tracks: Vec<Track> = (0..12)
            .map(|i| {
                Track::new(
                    format!("{i}.mp3"),
                    format!("Song {i}"),
                    format!("Artist {}", i % 3),
                    "Alb",
                    180,
                    AudioFormat::Mp3,
                )
            })
            .collect();
        let ids: Vec<Uuid> = tracks.iter().map(|t| t.id).collect();

        let run_order = |seed: u64| {
            let mut q = PlaybackQueue::with_seed(seed);
            q.set_shuffle(ShuffleMode::Random);
            q.set_source_tracks(ids.clone());
            let mut order = vec![q.current().unwrap()];
            while let Some(next) = q.advance(&tracks) {
                order.push(next);
            }
            order
        };

        let order_a = run_order(101);
        let order_b = run_order(202);
        assert_eq!(order_a.len(), ids.len());
        assert_eq!(order_b.len(), ids.len());
        // Must play every track exactly once before finishing.
        assert_eq!(order_a.iter().collect::<HashSet<_>>().len(), ids.len());
        assert_ne!(order_a, ids);
        assert_ne!(order_a, order_b);
    }

    #[test]
    fn interactive_up_next_reorder_remove_jump_and_clear() {
        let t1 = Track::new("1.mp3", "One", "A", "Alb", 180, AudioFormat::Mp3);
        let t2 = Track::new("2.mp3", "Two", "B", "Alb", 180, AudioFormat::Mp3);
        let t3 = Track::new("3.mp3", "Three", "C", "Alb", 180, AudioFormat::Mp3);
        let t4 = Track::new("4.mp3", "Four", "D", "Alb", 180, AudioFormat::Mp3);

        let mut q = PlaybackQueue::with_seed(9);
        q.set_source_tracks(vec![t1.id]);
        q.add_to_queue(t2.id);
        q.add_to_queue(t3.id);
        q.add_to_queue(t4.id);

        assert!(q.reorder_queue(2, 0)); // [t4, t2, t3]
        assert_eq!(q.up_next()[0], t4.id);
        assert_eq!(q.remove_from_queue(1), Some(t2.id)); // [t4, t3]
        assert_eq!(q.jump_to_queue_index(1), Some(t3.id)); // current = t3, up_next = [t4]
        assert_eq!(q.current(), Some(t3.id));
        assert_eq!(q.up_next().len(), 1);
        q.clear_queue();
        assert!(q.up_next().is_empty());
    }

    fn numbered_tracks(n: usize) -> Vec<Track> {
        (0..n)
            .map(|i| {
                Track::new(
                    format!("{i}.mp3"),
                    format!("Song {i}"),
                    format!("Artist {i}"),
                    "Alb",
                    180,
                    AudioFormat::Mp3,
                )
            })
            .collect()
    }

    #[test]
    fn moving_between_up_next_and_upcoming_changes_play_order() {
        let lib = numbered_tracks(5);
        let ids: Vec<Uuid> = lib.iter().map(|t| t.id).collect();
        let mut q = PlaybackQueue::with_seed(3);
        q.set_source_tracks(ids.clone()); // current 0, upcoming [1, 2, 3, 4]

        // Pull track 3 up into Up Next.
        assert!(q.move_item(&lib, QueueSection::Upcoming, 2, QueueSection::UpNext, 0));
        assert_eq!(q.up_next().iter().copied().collect::<Vec<_>>(), vec![ids[3]]);
        assert_eq!(q.preview_upcoming(&lib, 10), vec![ids[1], ids[2], ids[4]]);

        // Reorder the source tracks: 4 first.
        assert!(q.move_item(&lib, QueueSection::Upcoming, 2, QueueSection::Upcoming, 0));
        assert_eq!(q.preview_upcoming(&lib, 10), vec![ids[4], ids[1], ids[2]]);

        // Push track 3 back down, between 4 and 1.
        assert!(q.move_item(&lib, QueueSection::UpNext, 0, QueueSection::Upcoming, 1));
        assert!(q.up_next().is_empty());
        assert_eq!(q.preview_upcoming(&lib, 10), vec![ids[4], ids[3], ids[1], ids[2]]);

        let mut played = Vec::new();
        while let Some(id) = q.advance(&lib) {
            played.push(id);
        }
        assert_eq!(played, vec![ids[4], ids[3], ids[1], ids[2]]);
    }

    #[test]
    fn arranged_order_wraps_to_source_start_with_repeat_all() {
        let lib = numbered_tracks(3);
        let ids: Vec<Uuid> = lib.iter().map(|t| t.id).collect();
        let mut q = PlaybackQueue::with_seed(3);
        q.set_source_tracks(ids.clone());
        assert!(q.move_item(&lib, QueueSection::Upcoming, 1, QueueSection::Upcoming, 0));
        assert_eq!(q.preview_upcoming(&lib, 10), vec![ids[2], ids[1]]);

        assert_eq!(q.advance(&lib), Some(ids[2]));
        assert_eq!(q.advance(&lib), Some(ids[1]));
        assert!(!q.can_go_next());
        q.set_repeat(RepeatMode::All);
        assert!(q.can_go_next());
        assert_eq!(q.advance(&lib), Some(ids[0]));
        assert_eq!(q.advance(&lib), Some(ids[1]));
    }

    #[test]
    fn shuffled_track_moved_to_up_next_is_not_dealt_again() {
        let lib = numbered_tracks(6);
        let ids: Vec<Uuid> = lib.iter().map(|t| t.id).collect();
        let mut q = PlaybackQueue::with_seed(11);
        q.set_shuffle(ShuffleMode::Random);
        q.set_source_tracks(ids.clone());

        let preview = q.preview_upcoming(&lib, 10);
        let pulled = preview[3];
        assert!(q.move_item(&lib, QueueSection::Upcoming, 3, QueueSection::UpNext, 0));

        let mut played = vec![q.current().unwrap()];
        while let Some(id) = q.advance(&lib) {
            played.push(id);
        }
        assert_eq!(played[1], pulled);
        assert_eq!(played.len(), ids.len());
        assert_eq!(played.iter().collect::<HashSet<_>>().len(), ids.len());
    }

    #[test]
    fn editing_after_stepping_back_keeps_forward_history_in_order() {
        let lib = numbered_tracks(4);
        let ids: Vec<Uuid> = lib.iter().map(|t| t.id).collect();
        let mut q = PlaybackQueue::with_seed(5);
        q.set_source_tracks(ids.clone());
        q.skip_next(&lib);
        q.skip_next(&lib); // current 2
        q.previous(); // current 1, forward history [2]
        assert_eq!(q.preview_upcoming(&lib, 10), vec![ids[2], ids[3]]);

        assert!(q.move_item(&lib, QueueSection::Upcoming, 1, QueueSection::Upcoming, 0));
        assert_eq!(q.preview_upcoming(&lib, 10), vec![ids[3], ids[2]]);
        assert_eq!(q.advance(&lib), Some(ids[3]));
        assert_eq!(q.advance(&lib), Some(ids[2]));
        assert_eq!(q.advance(&lib), None);
    }
}
