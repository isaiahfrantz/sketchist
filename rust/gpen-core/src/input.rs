//! Input pipeline (SPEC §2.2/§3): normalized samples, the streamline
//! stabilizer, and the Stylus-Lab running stats — ported field-for-field from
//! `packages/engine/src/input/{types,stabilizer,streamStats,probe}.ts`.

/// Normalized stylus sample — the unit every tool consumes.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct StylusSample {
    pub x: f64,
    pub y: f64,
    /// ms timestamp on the event timeOrigin
    pub t: f64,
    /// 0..1; exactly [`PRESSURE_SENTINEL`] means "no sensor" (spec sentinel)
    pub pressure: f64,
    /// -90..90, 0 = no tilt hardware
    pub tilt_x: f64,
    pub tilt_y: f64,
    pub altitude_angle: Option<f64>,
    pub azimuth_angle: Option<f64>,
    pub twist: Option<f64>,
    pub pointer_type: PointerType,
    /// PointerEvent.buttons bitfield (barrel = bit 2, pen-eraser-end = bit 32)
    pub buttons: u32,
    pub is_primary: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PointerType {
    Pen,
    Mouse,
    Touch,
    /// anything else normalizes to the empty string in the TS reference
    None,
}

impl PointerType {
    pub fn from_id(s: &str) -> Self {
        match s {
            "pen" => Self::Pen,
            "mouse" => Self::Mouse,
            "touch" => Self::Touch,
            _ => Self::None,
        }
    }
}

/// The spec's "no sensor" pressure value (mouse/finger).
pub const PRESSURE_SENTINEL: f64 = 0.5;
/// Pen barrel button (PointerEvent.buttons bit 2).
pub const PEN_BUTTON_BARREL: u32 = 1 << 1;
/// Pen eraser end, as drivers report it (PointerEvent.buttons bit 32).
pub const PEN_BUTTON_ERASER: u32 = 1 << 5;

pub fn has_barrel_button(buttons: u32) -> bool {
    buttons & PEN_BUTTON_BARREL != 0
}
pub fn has_eraser_end(buttons: u32) -> bool {
    buttons & PEN_BUTTON_ERASER != 0
}
/// True when pressure reads exactly the spec's "no sensor" sentinel.
pub fn is_pressure_sentinel(pressure: f64) -> bool {
    pressure == PRESSURE_SENTINEL
}

/// Raw pointer event as delivered by the platform (Flutter pre-expands
/// coalesced samples on the Dart side; the Rust core sees one event at a time).
#[derive(Clone, Debug)]
pub struct PointerLike {
    pub client_x: f64,
    pub client_y: f64,
    pub time_stamp: f64,
    pub pressure: f64,
    pub tilt_x: Option<f64>,
    pub tilt_y: Option<f64>,
    pub altitude_angle: Option<f64>,
    pub azimuth_angle: Option<f64>,
    pub twist: Option<f64>,
    pub pointer_type: String,
    pub buttons: u32,
    pub is_primary: bool,
}

/// `probe.ts toSample` — field-for-field parity (unknown pointer types → None).
pub fn to_sample(e: &PointerLike) -> StylusSample {
    StylusSample {
        x: e.client_x,
        y: e.client_y,
        t: e.time_stamp,
        pressure: e.pressure,
        tilt_x: e.tilt_x.unwrap_or(0.0),
        tilt_y: e.tilt_y.unwrap_or(0.0),
        altitude_angle: e.altitude_angle,
        azimuth_angle: e.azimuth_angle,
        twist: e.twist,
        pointer_type: PointerType::from_id(&e.pointer_type),
        buttons: e.buttons,
        is_primary: e.is_primary,
    }
}
/// Streamline stabilizer: exponential smoothing with a speed-adaptive alpha.
/// At `amount = 0` passes through; at 0.9 heavily straightens fast strokes.
/// One state per active pointer (port of `stabilizer.ts`).
pub struct Stabilizer {
    pub amount: f64,
    x: f64,
    y: f64,
    started: bool,
}

impl Stabilizer {
    pub fn new(amount: f64) -> Self {
        Self { amount, x: 0.0, y: 0.0, started: false }
    }

    pub fn reset(&mut self, x: Option<f64>, y: Option<f64>) {
        self.started = false;
        if let (Some(x), Some(y)) = (x, y) {
            self.x = x;
            self.y = y;
            self.started = true;
        }
    }

    /// Smooth a raw point; returns the stabilized position.
    pub fn apply(&mut self, x: f64, y: f64) -> (f64, f64) {
        if !self.started {
            self.started = true;
            self.x = x;
            self.y = y;
            return (x, y);
        }
        if self.amount <= 0.0 {
            self.x = x;
            self.y = y;
            return (x, y);
        }
        let dx = x - self.x;
        let dy = y - self.y;
        let dist = (dx * dx + dy * dy).sqrt();
        // fast movement follows closer (lag kills control on quick lines);
        // slow movement gets the full smoothing (wobble removal)
        let follow = if self.amount >= 1.0 {
            1.0
        } else {
            (1.0 - self.amount + dist * 0.02).min(1.0)
        };
        self.x += dx * follow;
        self.y += dy * follow;
        (self.x, self.y)
    }
}

/// Replace x/y of every sample with its stabilized position; pressure/tilt/t
/// are kept (port of `stabilizeSamples`).
pub fn stabilize_samples(samples: &mut [StylusSample], amount: f64) {
    let mut st = Stabilizer::new(amount);
    for s in samples.iter_mut() {
        let (x, y) = st.apply(s.x, s.y);
        s.x = x;
        s.y = y;
    }
}

/// Lab readout stats (port of `streamStats.ts`): rolling quantile + rate.
#[derive(Default)]
pub struct Quantile {
    values: Vec<f64>,
}

impl Quantile {
    pub fn new() -> Self {
        Self { values: Vec::new() }
    }
    pub fn push(&mut self, v: f64) {
        self.values.push(v);
        if self.values.len() > 5000 {
            self.values.drain(..2500);
        }
    }
    pub fn count(&self) -> usize {
        self.values.len()
    }
    pub fn at(&self, q: f64) -> Option<f64> {
        if self.values.is_empty() {
            return None;
        }
        let mut s = self.values.clone();
        s.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));
        let idx = ((q * s.len() as f64) as usize).min(s.len() - 1);
        Some(s[idx])
    }
}

#[derive(Default)]
pub struct RateCounter {
    marks: Vec<f64>,
}

impl RateCounter {
    pub fn new() -> Self {
        Self { marks: Vec::new() }
    }
    pub fn tick(&mut self, now_ms: f64) {
        self.marks.push(now_ms);
    }
    /// events/sec over the trailing window
    pub fn rate(&mut self, now_ms: f64, window_ms: f64) -> f64 {
        let cutoff = now_ms - window_ms;
        self.marks.retain(|m| *m >= cutoff);
        (self.marks.len() as f64 * 1000.0) / window_ms
    }
}
#[cfg(test)]
mod tests {
    use super::*;

    fn raw(x: f64, y: f64, t: f64) -> PointerLike {
        PointerLike {
            client_x: x, client_y: y, time_stamp: t, pressure: 0.5,
            tilt_x: None, tilt_y: None, altitude_angle: None, azimuth_angle: None,
            twist: None, pointer_type: "pen".into(), buttons: 0, is_primary: true,
        }
    }

    fn sample(x: f64, y: f64, t: f64) -> StylusSample {
        StylusSample {
            x, y, t, pressure: 0.8, tilt_x: 0.0, tilt_y: 0.0,
            altitude_angle: None, azimuth_angle: None, twist: None,
            pointer_type: PointerType::Pen, buttons: 0, is_primary: true,
        }
    }

    #[test]
    fn to_sample_field_parity() {
        let s = to_sample(&raw(12.5, 34.0, 7.0));
        assert_eq!((s.x, s.y, s.t), (12.5, 34.0, 7.0));
        assert!(is_pressure_sentinel(s.pressure));
        assert_eq!(s.tilt_x, 0.0);
        assert_eq!(s.pointer_type, PointerType::Pen);
        let mut e = raw(0.0, 0.0, 0.0);
        e.pointer_type = "eraser".into();
        assert_eq!(to_sample(&e).pointer_type, PointerType::None);
    }

    #[test]
    fn pressure_sentinel_and_pen_buttons() {
        assert!(is_pressure_sentinel(0.5));
        assert!(!is_pressure_sentinel(0.4999));
        assert!(!is_pressure_sentinel(0.0));
        assert!(has_barrel_button(0b10));
        assert!(!has_barrel_button(0b01));
        assert!(has_eraser_end(0b100000));
        assert!(has_eraser_end(0b100010));
        assert!(!has_eraser_end(0b10));
    }

    #[test]
    fn stabilizer_passthrough_and_first_point() {
        let mut a = Stabilizer::new(0.0);
        assert_eq!(a.apply(3.0, 4.0), (3.0, 4.0));
        assert_eq!(a.apply(9.0, 9.0), (9.0, 9.0));
        let mut b = Stabilizer::new(0.5);
        assert_eq!(b.apply(1.0, 2.0), (1.0, 2.0)); // first point never lags
    }

    #[test]
    fn stabilizer_follow_formula() {
        let mut s = Stabilizer::new(0.5);
        s.apply(10.0, 10.0);
        // dx=10, dist=10 → follow = min(1, 0.5 + 0.2) = 0.7
        let (x, y) = s.apply(20.0, 10.0);
        assert!((x - 17.0).abs() < 1e-9);
        assert!((y - 10.0).abs() < 1e-9);
    }

    #[test]
    fn stabilizer_fast_moves_snap() {
        let mut s = Stabilizer::new(0.9);
        s.apply(0.0, 0.0);
        // dist=100 → follow = min(1, 0.1 + 2) = 1
        assert_eq!(s.apply(100.0, 0.0), (100.0, 0.0));
    }

    #[test]
    fn stabilize_samples_keeps_pressure_and_time() {
        // dist=20 with amount=0.5 → follow = 0.5+0.4 = 0.9 → x = 18 (smoothed)
        let mut ss = vec![sample(0.0, 0.0, 1.0), sample(20.0, 0.0, 2.0)];
        stabilize_samples(&mut ss, 0.5);
        assert_eq!(ss[0].t, 1.0);
        assert_eq!(ss[1].pressure, 0.8);
        assert!(ss[1].x > 0.0 && ss[1].x < 20.0);
        assert_eq!(ss[1].y, 0.0);
    }

    #[test]
    fn quantile_indices_empty_and_trim() {
        let mut q = Quantile::new();
        assert_eq!(q.at(0.5), None);
        for v in [4.0, 1.0, 3.0, 2.0] {
            q.push(v);
        }
        assert_eq!(q.at(0.0), Some(1.0));
        assert_eq!(q.at(0.5), Some(3.0)); // floor(0.5*4)=2 → sorted[2]
        assert_eq!(q.at(0.99), Some(4.0)); // clamped to last
        for i in 0..5000 {
            q.push(i as f64);
        }
        // one trim at 5001 → 2501, then 3 more pushes → 2504 (TS splice parity)
        assert_eq!(q.count(), 2504);
    }

    #[test]
    fn rate_counter_trailing_window() {
        let mut r = RateCounter::new();
        r.tick(0.0);
        r.tick(100.0);
        r.tick(200.0);
        assert_eq!(r.rate(200.0, 1000.0), 3.0);
        assert_eq!(r.rate(1200.0, 1000.0), 1.0); // only the 200 mark survives
    }
}
