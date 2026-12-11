//! Shared audio/video sender timestamp mapping. Buffer compressed media, not pixels.
use anyhow::{Result, ensure};
use serde::{Deserialize, Serialize};
use std::time::{Duration, Instant};
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct PlaybackConfig {
    pub buffer_ms: u32,
}
impl PlaybackConfig {
    pub fn validate(self) -> Result<()> {
        ensure!(self.buffer_ms <= 1000, "playback.buffer_ms must be 0..1000");
        Ok(())
    }
}
#[derive(Clone, Copy)]
pub struct Timeline {
    origin_us: u64,
    origin: Instant,
    newest_us: u64,
    last_received: Instant,
    late_window_start: Instant,
    min_late: Option<Duration>,
}
impl Timeline {
    pub fn new(micros: u64, received: Instant) -> Self {
        Self {
            origin_us: micros,
            origin: received,
            newest_us: micros,
            last_received: received,
            late_window_start: received,
            min_late: None,
        }
    }
    /// Re-anchor after restart/long suspension; track clock drift in both directions so buffers stay centered.
    pub fn observe(&mut self, micros: u64, received: Instant) -> bool {
        let reset = micros.saturating_add(2_000_000) < self.newest_us
            || micros > self.newest_us.saturating_add(2_000_000)
            || received.saturating_duration_since(self.last_received) > Duration::from_secs(3);
        if reset {
            *self = Self::new(micros, received);
        } else {
            let delta = Duration::from_micros(micros.abs_diff(self.origin_us));
            let predicted = if micros >= self.origin_us {
                self.origin.checked_add(delta)
            } else {
                self.origin.checked_sub(delta)
            };
            if let Some(predicted) = predicted {
                if received < predicted {
                    self.min_late = Some(Duration::ZERO);
                    let early = predicted.saturating_duration_since(received);
                    let slew = (early / 4).min(Duration::from_millis(10));
                    if let Some(adjusted) = self.origin.checked_sub(slew) {
                        self.origin = adjusted;
                    }
                } else {
                    let late = received.saturating_duration_since(predicted);
                    self.min_late = Some(self.min_late.map_or(late, |m| m.min(late)));
                }
            }
            if received.saturating_duration_since(self.late_window_start) >= Duration::from_secs(2)
            {
                if let Some(min_late) = self.min_late
                    && min_late > Duration::from_millis(2)
                {
                    let slew = (min_late / 4).min(Duration::from_millis(10));
                    if let Some(adjusted) = self.origin.checked_add(slew) {
                        self.origin = adjusted;
                    }
                }
                self.late_window_start = received;
                self.min_late = None;
            }
        }
        self.newest_us = self.newest_us.max(micros);
        self.last_received = received;
        reset
    }
    pub fn deadline(self, micros: u64, buffer_ms: u32) -> Instant {
        let delta = Duration::from_micros(micros.abs_diff(self.origin_us));
        let base = if micros >= self.origin_us {
            self.origin.checked_add(delta).unwrap_or(self.origin)
        } else {
            self.origin.checked_sub(delta).unwrap_or(self.origin)
        };
        base.checked_add(Duration::from_millis(buffer_ms.into()))
            .unwrap_or(base)
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn audio_and_video_share_deadlines_despite_bursty_arrival() {
        let start = Instant::now();
        let mut timeline = Timeline::new(1_000_000, start);
        assert!(!timeline.observe(1_080_000, start + Duration::from_millis(160)));
        assert_eq!(
            timeline.deadline(1_080_000, 200),
            start + Duration::from_millis(280)
        );
        assert_eq!(
            timeline.deadline(1_090_000, 200),
            start + Duration::from_millis(290)
        );
        assert_eq!(
            timeline.deadline(990_000, 200),
            start + Duration::from_millis(190)
        );
        assert!(timeline.observe(0, start + Duration::from_secs(4)));
        assert_eq!(timeline.deadline(0, 1000), start + Duration::from_secs(5));
        assert!(PlaybackConfig { buffer_ms: 1001 }.validate().is_err());
    }

    #[test]
    fn timeline_tracks_positive_clock_drift_over_long_sessions() {
        let start = Instant::now();
        let mut timeline = Timeline::new(0, start);
        // Simulate sender running 50 ppm slower than receiver wall clock over 30 minutes (1800 s => 90 ms drift).
        for step in 1..=900 {
            let pts_us = step * 2_000_000;
            let drift_us = step * 100;
            let received = start + Duration::from_micros(pts_us + drift_us);
            assert!(!timeline.observe(pts_us, received));
        }
        let last_pts = 900 * 2_000_000;
        let last_received = start + Duration::from_micros(last_pts + 900 * 100);
        let deadline = timeline.deadline(last_pts, 200);
        let head = deadline.saturating_duration_since(last_received);
        assert!(
            head >= Duration::from_millis(195) && head <= Duration::from_millis(205),
            "expected buffer to remain centered near 200 ms, got {head:?}"
        );
    }
}
