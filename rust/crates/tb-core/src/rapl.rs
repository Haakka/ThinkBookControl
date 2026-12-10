#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RaplSample {
    pub energy_counter: u32,
    pub energy_unit_exponent: i64,
    pub uptime_ns: u64,
}

impl RaplSample {
    pub fn from_registers(
        power_unit_register: u64,
        package_energy_register: u64,
        uptime_ns: u64,
    ) -> Self {
        Self {
            energy_counter: package_energy_register as u32,
            energy_unit_exponent: ((power_unit_register >> 8) & 0x1f) as i64,
            uptime_ns,
        }
    }
}

#[derive(Default)]
pub struct RaplPowerCalculator {
    previous: Option<RaplSample>,
}

impl RaplPowerCalculator {
    pub fn reset(&mut self) {
        self.previous = None;
    }

    pub fn update(&mut self, sample: RaplSample) -> Option<f64> {
        let previous = self.previous.replace(sample)?;
        if sample.energy_unit_exponent != previous.energy_unit_exponent
            || !(0..=31).contains(&sample.energy_unit_exponent)
        {
            return None;
        }
        let dt = sample.uptime_ns.checked_sub(previous.uptime_ns)? as f64 / 1_000_000_000.0;
        if !(0.2..=10.0).contains(&dt) {
            return None;
        }
        let delta = sample.energy_counter.wrapping_sub(previous.energy_counter);
        let watts = f64::from(delta) * 2f64.powi(-(sample.energy_unit_exponent as i32)) / dt;
        (0.0..=250.0).contains(&watts).then_some(watts)
    }
}
