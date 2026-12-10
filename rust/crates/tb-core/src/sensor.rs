use std::{array, ops::RangeInclusive};

#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct EcReading {
    pub cpu_c: Option<f64>,
    pub gpu_c: Option<f64>,
    pub skin_c: Option<f64>,
    pub fan1_rpm: Option<i64>,
    pub fan2_rpm: Option<i64>,
}

#[derive(Default)]
struct Channel {
    clean: [f64; 3],
    count: usize,
    pending: Option<f64>,
    previous_out_of_range: bool,
}

impl Channel {
    fn filter(
        &mut self,
        value: Option<f64>,
        range: RangeInclusive<f64>,
        jump: f64,
        hold_out_of_range: bool,
    ) -> (Option<f64>, bool) {
        let Some(value) = value else {
            self.pending = None;
            self.previous_out_of_range = false;
            return (None, false);
        };
        let last = self.clean[..self.count].last().copied();
        if !range.contains(&value) {
            self.pending = None;
            let held = if hold_out_of_range && !self.previous_out_of_range {
                last
            } else {
                None
            };
            self.previous_out_of_range = true;
            return (held, true);
        }
        self.previous_out_of_range = false;
        if let Some(last) = last {
            let mut sorted = self.clean;
            sorted[..self.count].sort_by(f64::total_cmp);
            let median = sorted[self.count / 2];
            if (value - last).abs() > jump && (value - median).abs() > jump {
                if !self
                    .pending
                    .is_some_and(|pending| (pending > last) == (value > last))
                {
                    self.pending = Some(value);
                    return (Some(last), true);
                }
                // A second fresh reading confirms the step and seeds a new window.
                self.count = 0;
            }
        }
        self.pending = None;
        if self.count == self.clean.len() {
            self.clean.rotate_left(1);
            self.count -= 1;
        }
        self.clean[self.count] = value;
        self.count += 1;
        (Some(value), false)
    }
}

#[derive(Default)]
pub struct SensorSanitizer {
    sensor_glitches_rejected: i64,
    rapl_glitches_rejected: i64,
    ec: [Channel; 5],
    nvrm_gpu: Channel,
    gpu_memory: Channel,
    rapl: Channel,
}

impl SensorSanitizer {
    pub const DIE_TEMPERATURE_RANGE: RangeInclusive<f64> = 5.0..=125.0;
    pub const SKIN_TEMPERATURE_RANGE: RangeInclusive<f64> = 5.0..=90.0;
    pub const FAN_RPM_RANGE: RangeInclusive<i64> = 0..=8000;
    pub const PACKAGE_POWER_RANGE: RangeInclusive<f64> = 0.0..=180.0;
    pub const GPU_POWER_RANGE: RangeInclusive<f64> = 0.0..=180.0;
    pub const GPU_POWER_LIMIT_RANGE: RangeInclusive<f64> = 1.0..=250.0;
    pub const GPU_UTILIZATION_RANGE: RangeInclusive<i64> = 0..=100;
    pub const GPU_CLOCK_RANGE_MHZ: RangeInclusive<i64> = 0..=50_000;

    pub fn sensor_glitches_rejected(&self) -> i64 {
        self.sensor_glitches_rejected
    }

    pub fn rapl_glitches_rejected(&self) -> i64 {
        self.rapl_glitches_rejected
    }

    pub fn reset(&mut self) {
        *self = Self {
            sensor_glitches_rejected: self.sensor_glitches_rejected,
            rapl_glitches_rejected: self.rapl_glitches_rejected,
            ..Self::default()
        };
    }

    /// Pass each distinct EC sweep once so a cached sample cannot confirm a spike.
    pub fn sanitize_ec(&mut self, reading: EcReading) -> EcReading {
        let fan_range = *Self::FAN_RPM_RANGE.start() as f64..=*Self::FAN_RPM_RANGE.end() as f64;
        let inputs = [
            (reading.cpu_c, Self::DIE_TEMPERATURE_RANGE, 18.0),
            (reading.gpu_c, Self::DIE_TEMPERATURE_RANGE, 18.0),
            (reading.skin_c, Self::SKIN_TEMPERATURE_RANGE, 18.0),
            (
                reading.fan1_rpm.map(|rpm| rpm as f64),
                fan_range.clone(),
                1800.0,
            ),
            (reading.fan2_rpm.map(|rpm| rpm as f64), fan_range, 1800.0),
        ];
        let mut inputs = inputs.into_iter();
        let [cpu_c, gpu_c, skin_c, fan1, fan2] = array::from_fn(|index| {
            let (value, range, jump) = inputs.next().expect("one input per EC channel");
            let (value, rejected) = self.ec[index].filter(value, range, jump, true);
            self.sensor_glitches_rejected += i64::from(rejected);
            value
        });
        EcReading {
            cpu_c,
            gpu_c,
            skin_c,
            fan1_rpm: fan1.map(|rpm| rpm as i64),
            fan2_rpm: fan2.map(|rpm| rpm as i64),
        }
    }

    pub fn sanitize_nvrm_gpu(&mut self, value: Option<f64>) -> Option<f64> {
        let (value, rejected) =
            self.nvrm_gpu
                .filter(value, Self::DIE_TEMPERATURE_RANGE, 18.0, false);
        self.sensor_glitches_rejected += i64::from(rejected);
        value
    }

    pub fn sanitize_gpu_memory_temperature(&mut self, value: Option<f64>) -> Option<f64> {
        let (value, rejected) =
            self.gpu_memory
                .filter(value, Self::DIE_TEMPERATURE_RANGE, 18.0, false);
        self.sensor_glitches_rejected += i64::from(rejected);
        value
    }

    pub fn sanitize_gpu_power(&mut self, value: Option<f64>) -> Option<f64> {
        self.validated(value, Self::GPU_POWER_RANGE)
    }

    pub fn sanitize_gpu_power_limit(&mut self, value: Option<f64>) -> Option<f64> {
        self.validated(value, Self::GPU_POWER_LIMIT_RANGE)
    }

    pub fn sanitize_gpu_utilization(&mut self, value: Option<i64>) -> Option<i64> {
        self.validated(value, Self::GPU_UTILIZATION_RANGE)
    }

    pub fn sanitize_gpu_clock(&mut self, value: Option<i64>) -> Option<i64> {
        self.validated(value, Self::GPU_CLOCK_RANGE_MHZ)
    }

    pub fn sanitize_gpu_vram(&mut self, total_bytes: u64, free_bytes: u64) -> Option<(u64, u64)> {
        if total_bytes == 0 || free_bytes > total_bytes {
            self.sensor_glitches_rejected += 1;
            return None;
        }
        Some((total_bytes, total_bytes - free_bytes))
    }

    pub fn sanitize_rapl(&mut self, value: Option<f64>) -> Option<f64> {
        let (value, rejected) = self
            .rapl
            .filter(value, Self::PACKAGE_POWER_RANGE, 75.0, false);
        self.rapl_glitches_rejected += i64::from(rejected);
        value
    }

    fn validated<T: PartialOrd>(
        &mut self,
        value: Option<T>,
        range: RangeInclusive<T>,
    ) -> Option<T> {
        value.filter(|value| {
            let valid = range.contains(value);
            self.sensor_glitches_rejected += i64::from(!valid);
            valid
        })
    }
}
