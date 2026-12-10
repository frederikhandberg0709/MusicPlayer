//! QML singleton that decides when hover tooltips appear.
//!
//! Mirrors HappyNotes' `HoverPreviewState`: the first tooltip waits for
//! `initialDelayMs`, and once one has been shown, moving straight to another
//! target (within `HOVER_ACCELERATION_WINDOW_MS` of the last one hiding)
//! shows the next after only `ACCELERATED_HOVER_DELAY_MS`.
//!
//! Each `PillToolTip` takes an id from `allocateId()` and binds
//! `shown: TooltipController.activeId === id`, so a tooltip hides as soon as
//! another one takes over, even if Qt delivers its hover exit late.

use std::pin::Pin;
use std::time::Instant;

use cxx_qt::CxxQtType;

pub const INITIAL_HOVER_DELAY_MS: i32 = 450;
pub const ACCELERATED_HOVER_DELAY_MS: i32 = 100;
pub const HOVER_ACCELERATION_WINDOW_MS: i64 = 1000;

#[cxx_qt::bridge]
mod ffi {
    extern "RustQt" {
        #[qobject]
        #[qml_element]
        #[qml_singleton]
        #[qproperty(i32, active_id, READ, NOTIFY, cxx_name = "activeId")]
        #[qproperty(i32, initial_delay_ms, cxx_name = "initialDelayMs")]
        type TooltipController = super::TooltipControllerRust;

        /// Returns a fresh, non-zero id for one tooltip instance.
        #[qinvokable]
        #[cxx_name = "allocateId"]
        fn allocate_id(self: Pin<&mut TooltipController>) -> i32;

        /// Pointer entered the tooltip's target. Returns the delay in ms before
        /// calling `markShown`, or -1 when no timer should be scheduled.
        #[qinvokable]
        #[cxx_name = "hoverEnter"]
        fn hover_enter(self: Pin<&mut TooltipController>, id: i32) -> i32;

        /// Pointer left the target (or it was pressed / disabled).
        #[qinvokable]
        #[cxx_name = "hoverExit"]
        fn hover_exit(self: Pin<&mut TooltipController>, id: i32);

        /// The tooltip's delay timer fired. Returns whether it is now shown.
        #[qinvokable]
        #[cxx_name = "markShown"]
        fn mark_shown(self: Pin<&mut TooltipController>, id: i32) -> bool;

        /// Hide everything (window deactivated, menu opened, scroll...).
        /// `recordAcceleration` keeps the fast follow-up delay armed.
        #[qinvokable]
        fn dismiss(self: Pin<&mut TooltipController>, record_acceleration: bool);
    }
}

pub struct TooltipControllerRust {
    state: TooltipState,
    active_id: i32,
    initial_delay_ms: i32,
    next_id: i32,
    epoch: Instant,
}

impl Default for TooltipControllerRust {
    fn default() -> Self {
        Self {
            state: TooltipState::default(),
            active_id: 0,
            initial_delay_ms: INITIAL_HOVER_DELAY_MS,
            next_id: 0,
            epoch: Instant::now(),
        }
    }
}

impl TooltipControllerRust {
    fn now_ms(&self) -> i64 {
        self.epoch.elapsed().as_millis() as i64
    }
}

impl ffi::TooltipController {
    fn allocate_id(mut self: Pin<&mut Self>) -> i32 {
        let mut rust = self.as_mut().rust_mut();
        rust.next_id = rust.next_id.wrapping_add(1).max(1);
        rust.next_id
    }

    fn hover_enter(mut self: Pin<&mut Self>, id: i32) -> i32 {
        let now = self.rust().now_ms();
        let decision = self.as_mut().rust_mut().state.hover_enter(id, now);
        self.as_mut().sync_active_id();
        match decision {
            HoverEnter::AlreadyShown => -1,
            HoverEnter::Schedule { accelerated: true } => ACCELERATED_HOVER_DELAY_MS,
            HoverEnter::Schedule { accelerated: false } => self.rust().initial_delay_ms.max(1),
        }
    }

    fn hover_exit(mut self: Pin<&mut Self>, id: i32) {
        let now = self.rust().now_ms();
        self.as_mut().rust_mut().state.hover_exit(id, now);
        self.sync_active_id();
    }

    fn mark_shown(mut self: Pin<&mut Self>, id: i32) -> bool {
        let shown = self.as_mut().rust_mut().state.mark_shown(id);
        self.sync_active_id();
        shown
    }

    fn dismiss(mut self: Pin<&mut Self>, record_acceleration: bool) {
        let now = self.rust().now_ms();
        self.as_mut()
            .rust_mut()
            .state
            .dismiss(now, record_acceleration);
        self.sync_active_id();
    }

    fn sync_active_id(mut self: Pin<&mut Self>) {
        let next = self.rust().state.active.unwrap_or(0);
        if self.rust().active_id != next {
            self.as_mut().rust_mut().active_id = next;
            self.active_id_changed();
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HoverEnter {
    /// This target's tooltip is already visible; nothing to schedule.
    AlreadyShown,
    /// Start the delay timer.
    Schedule { accelerated: bool },
}

#[derive(Debug, Default)]
pub struct TooltipState {
    hovered: Option<i32>,
    active: Option<i32>,
    last_dismiss_ms: Option<i64>,
}

impl TooltipState {
    fn within_acceleration_window(&self, now_ms: i64) -> bool {
        self.last_dismiss_ms.is_some_and(|dismissed| {
            (0..HOVER_ACCELERATION_WINDOW_MS).contains(&now_ms.saturating_sub(dismissed))
        })
    }

    pub fn hover_enter(&mut self, id: i32, now_ms: i64) -> HoverEnter {
        if self.active == Some(id) {
            self.hovered = Some(id);
            return HoverEnter::AlreadyShown;
        }
        // Switching away from a visible tooltip hides it and arms acceleration.
        if self.active.take().is_some() {
            self.last_dismiss_ms = Some(now_ms);
        }
        self.hovered = Some(id);
        HoverEnter::Schedule {
            accelerated: self.within_acceleration_window(now_ms),
        }
    }

    pub fn hover_exit(&mut self, id: i32, now_ms: i64) {
        // A stale exit from a target the pointer already left is ignored.
        if self.hovered == Some(id) {
            self.hovered = None;
        }
        if self.active == Some(id) {
            self.active = None;
            self.last_dismiss_ms = Some(now_ms);
        }
    }

    pub fn mark_shown(&mut self, id: i32) -> bool {
        if self.hovered != Some(id) && self.active != Some(id) {
            return false;
        }
        self.active = Some(id);
        true
    }

    pub fn dismiss(&mut self, now_ms: i64, record_acceleration: bool) {
        if !record_acceleration {
            self.last_dismiss_ms = None;
        } else if self.active.is_some() {
            self.last_dismiss_ms = Some(now_ms);
        }
        self.hovered = None;
        self.active = None;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SLOW: HoverEnter = HoverEnter::Schedule { accelerated: false };
    const FAST: HoverEnter = HoverEnter::Schedule { accelerated: true };

    #[test]
    fn first_hover_uses_initial_delay() {
        let mut s = TooltipState::default();
        assert_eq!(s.hover_enter(1, 0), SLOW);
        assert!(s.mark_shown(1));
        assert_eq!(s.active, Some(1));
    }

    #[test]
    fn moving_between_targets_accelerates() {
        let mut s = TooltipState::default();
        s.hover_enter(1, 0);
        s.mark_shown(1);
        s.hover_exit(1, 1000);
        assert_eq!(s.hover_enter(2, 1200), FAST);
    }

    #[test]
    fn acceleration_expires() {
        let mut s = TooltipState::default();
        s.hover_enter(1, 0);
        s.mark_shown(1);
        s.hover_exit(1, 1000);
        assert_eq!(s.hover_enter(2, 2000), SLOW);
    }

    #[test]
    fn leaving_before_shown_does_not_accelerate() {
        let mut s = TooltipState::default();
        s.hover_enter(1, 0);
        s.hover_exit(1, 100);
        assert!(!s.mark_shown(1));
        assert_eq!(s.hover_enter(2, 200), SLOW);
    }

    #[test]
    fn enter_before_late_exit_hides_previous() {
        let mut s = TooltipState::default();
        s.hover_enter(1, 0);
        s.mark_shown(1);
        assert_eq!(s.hover_enter(2, 600), FAST);
        assert_eq!(s.active, None);
        s.hover_exit(1, 601); // stale
        assert!(s.mark_shown(2));
        assert_eq!(s.active, Some(2));
    }

    #[test]
    fn reentering_shown_target_keeps_it() {
        let mut s = TooltipState::default();
        s.hover_enter(1, 0);
        s.mark_shown(1);
        assert_eq!(s.hover_enter(1, 10), HoverEnter::AlreadyShown);
    }

    #[test]
    fn dismiss_without_acceleration_resets_delay() {
        let mut s = TooltipState::default();
        s.hover_enter(1, 0);
        s.mark_shown(1);
        s.dismiss(500, false);
        assert_eq!(s.hover_enter(2, 600), SLOW);
    }
}
