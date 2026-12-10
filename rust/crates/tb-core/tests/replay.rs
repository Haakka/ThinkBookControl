use serde::Serialize;
use serde::de::DeserializeOwned;
use serde_json::{Value, json};
use tb_core::*;
use tb_protocol::*;

fn decode<T: DeserializeOwned>(value: &Value) -> T {
    serde_json::from_value(value.clone()).unwrap_or_else(|error| panic!("{error}: {value}"))
}

fn read(data: &str) -> Value {
    serde_json::from_str(data).unwrap()
}

/// Enforce the presence and type of every fixture field. Integers, booleans,
/// strings and nulls compare exactly; only floating fields in Rust get tolerance.
fn compare(actual: &Value, expected: &Value, path: &str) {
    match (actual, expected) {
        (Value::Object(actual), Value::Object(expected)) => {
            assert_eq!(
                actual.keys().collect::<Vec<_>>(),
                expected.keys().collect::<Vec<_>>(),
                "{path}"
            );
            for (key, value) in actual {
                compare(value, &expected[key], &format!("{path}.{key}"));
            }
        }
        (Value::Array(actual), Value::Array(expected)) => {
            assert_eq!(actual.len(), expected.len(), "{path}");
            for (index, (value, expected)) in actual.iter().zip(expected).enumerate() {
                compare(value, expected, &format!("{path}[{index}]"));
            }
        }
        (Value::Number(actual), Value::Number(expected)) if actual.is_f64() => {
            let (a, e) = (actual.as_f64().unwrap(), expected.as_f64().unwrap());
            assert!((a - e).abs() <= 1e-6, "{path}: actual {a}, expected {e}");
        }
        _ => assert_eq!(actual, expected, "{path}"),
    }
}

fn optional(output: &mut Value, key: &str, value: Option<impl Serialize>) {
    if let Some(value) = value {
        output[key] = serde_json::to_value(value).unwrap();
    }
}

#[test]
fn thermal_safety_replay() {
    let fixture = read(include_str!(
        "../../../../protocol/replay/thermal_safety_replay.json"
    ));
    let initial = &fixture["initial"];
    let limits = decode(&initial["limits"]);
    let profile: ScenarioProfile = decode(&initial["profile"]);
    let mut controller = ThermalController::new(
        limits,
        profile.smoothing.clone(),
        decode(&initial["observeOnly"]),
    );
    controller.configure(&profile, limits);
    let mut sanitizer = SensorSanitizer::default();

    for step in fixture["steps"].as_array().unwrap() {
        let ev = &step["event"];
        let now = ev["now"].as_f64().unwrap();
        let date = UnixMillis::Fractional(1_765_320_000_000.0 + now * 1000.0);
        let mut decision = None;
        let mut ec = EcReading::default();
        let mut nvrm = None;
        let mut cleared = None;
        match ev["action"].as_str().unwrap() {
            "tick" => {
                ec = sanitizer.sanitize_ec(EcReading {
                    cpu_c: ev["rawEcCpuC"].as_f64(),
                    gpu_c: ev["rawEcGpuC"].as_f64(),
                    skin_c: ev["rawEcCpuSkinC"].as_f64(),
                    fan1_rpm: ev["rawFan1RPM"].as_i64(),
                    fan2_rpm: ev["rawFan2RPM"].as_i64(),
                });
                nvrm = sanitizer.sanitize_nvrm_gpu(ev["rawNvrmGpuC"].as_f64());
                decision = Some(controller.step(ThermalSample {
                    now,
                    ec_cpu_c: ec.cpu_c,
                    ec_gpu_c: ec.gpu_c,
                    nvrm_gpu_c: nvrm,
                    measured_rpm: [ec.fan1_rpm, ec.fan2_rpm],
                    full_speed: ev["fullSpeed"].as_bool().unwrap_or(false),
                    driver_flags: ev["driverFlags"].as_u64().unwrap_or(0).try_into().unwrap(),
                    feedforward_rpm:
                        decode::<Option<FanRPM>>(&ev["feedforward"]).unwrap_or_default(),
                    shared_heatsink_delta_override_rpm:
                        ev["sharedHeatsinkDeltaOverrideRPM"].as_i64(),
                    counts_toward_warmup: ev["countsTowardWarmup"].as_bool().unwrap_or(true),
                }));
            }
            "setProfile" => controller.configure(&decode(&ev["profile"]), limits),
            "setManual" => controller.set_manual_fan(
                FanRPM::new(
                    ev["fan1RPM"].as_i64().unwrap_or(2500),
                    ev["fan2RPM"].as_i64().unwrap_or(2500),
                ),
                ev["durationSec"].as_f64(),
                now,
                date,
            ),
            "clearManual" => controller.clear_manual_fan(),
            "triggerBlast" => controller.trigger_turbo_blast(
                ev["durationSec"]
                    .as_f64()
                    .unwrap_or(TurboBlastState::DEFAULT_DURATION),
                now,
                date,
            ),
            "cancelBlast" => controller.cancel_turbo_blast(),
            "clearFault" => {
                cleared = Some(
                    controller.clear_fault_latch(ev["sensorsHealthy"].as_bool().unwrap_or(true)),
                )
            }
            "markAdminRevoked" => controller.mark_admin_revoked(),
            "resetSanitizer" => sanitizer.reset(),
            action => panic!("unknown thermal replay action {action}"),
        }
        let decision = decision.unwrap_or_else(|| ThermalDecision {
            action: FanControlAction::Observe,
            targets: FanRPM::default(),
            reason: "command".into(),
            effective_cpu_c: None,
            effective_gpu_c: None,
            thermal_fuse_active: false,
        });
        let mut actual = json!({
            "action": decision.action,
            "targets": decision.targets,
            "reason": decision.reason,
            "thermalFuseActive": decision.thermal_fuse_active,
            "adminRevoked": controller.admin_revoked(),
            "sensorGlitchesRejected": sanitizer.sensor_glitches_rejected(),
        });
        optional(&mut actual, "effectiveCpuC", decision.effective_cpu_c);
        optional(&mut actual, "effectiveGpuC", decision.effective_gpu_c);
        optional(&mut actual, "sanitizedEcCpuC", ec.cpu_c);
        optional(&mut actual, "sanitizedEcGpuC", ec.gpu_c);
        optional(&mut actual, "sanitizedNvrmGpuC", nvrm);
        optional(&mut actual, "sanitizedFan1RPM", ec.fan1_rpm);
        optional(&mut actual, "sanitizedFan2RPM", ec.fan2_rpm);
        optional(&mut actual, "clearFaultSucceeded", cleared);
        optional(&mut actual, "faultLatched", controller.fault_latched());
        compare(&actual, &step["expected"], step["label"].as_str().unwrap());
    }
}

#[test]
fn cooperative_replay() {
    let fixture = read(include_str!(
        "../../../../protocol/replay/cooperative_replay.json"
    ));
    let steps = fixture["steps"].as_array().unwrap();
    let epoch_ms = steps[0]["input"]["nowMs"].as_i64().unwrap();
    let mut controller = CooperativeController::default();

    for step in steps {
        let ev = &step["input"];
        let now_ms = ev["nowMs"].as_i64().unwrap();
        let input = CooperativeInput {
            now: (now_ms - epoch_ms) as f64 / 1000.0,
            config: decode(&ev["config"]),
            profile: decode(&ev["profile"]),
            power_source: decode(&ev["powerSource"]),
            ec_cpu_c: ev["ecCpuC"].as_f64(),
            effective_gpu_c: ev["effectiveGpuC"].as_f64(),
            ec_cpu_skin_c: ev["ecCpuSkinC"].as_f64(),
            gpu_p_state: ev["gpuPState"].as_i64(),
            cpu_package_power_w: ev["cpuPackagePowerW"].as_f64(),
            gpu_power_w: ev["gpuPowerW"].as_f64(),
            gpu_power_avg_w: ev["gpuPowerAvgW"].as_f64(),
            gpu_power_limit_w: ev["gpuPowerLimitW"].as_f64(),
            gpu_util_pct: ev["gpuUtilPct"].as_i64(),
            gpu_throttle_reasons: decode(&ev["gpuThrottleReasons"]),
            gpu_power_fresh: decode(&ev["gpuPowerFresh"]),
            gpu_power_sample_at: ev["gpuPowerSampleAt"].as_f64(),
            ec_cross_spl_w: ev["ecCrossSplW"].as_i64(),
            observe_only: decode(&ev["observeOnly"]),
            auto_co_busy: decode(&ev["autoCoBusy"]),
            smu_trial_active: decode(&ev["smuTrialActive"]),
            smu_inhibited: decode(&ev["smuInhibited"]),
            is_emergency: decode(&ev["isEmergency"]),
            is_turbo_blast: decode(&ev["isTurboBlast"]),
            is_manual_fan: decode(&ev["isManualFan"]),
            current_applied_smu: decode(&ev["currentAppliedSmu"]),
        };
        let result = controller.step(&input, decode(&ev["allowSmuWrite"]));
        if decode::<bool>(&ev["recordSmuApplyAfterStep"]) && result.recommended_smu_limits.is_some()
        {
            controller.record_smu_apply(input.now, UnixMillis::Integer(now_ms));
        }
        let mut actual = json!({
            "status": result.status,
            "feedforwardRPM": result.feedforward_rpm,
            "shouldRestoreBaseProfile": result.should_restore_base_profile,
        });
        optional(
            &mut actual,
            "recommendedSmuLimits",
            result.recommended_smu_limits,
        );
        optional(
            &mut actual,
            "sharedHeatsinkDeltaOverrideRPM",
            result.shared_heatsink_delta_override_rpm,
        );
        compare(&actual, &step["expected"], ev["label"].as_str().unwrap());
    }
}

#[test]
fn rapl_replay() {
    let fixture = read(include_str!("../../../../protocol/replay/rapl_replay.json"));
    let mut calculator = RaplPowerCalculator::default();
    for step in fixture["steps"].as_array().unwrap() {
        if decode(&step["resetBefore"]) {
            calculator.reset();
        }
        let watts = calculator.update(RaplSample {
            energy_counter: decode(&step["energyCounter"]),
            energy_unit_exponent: decode(&step["energyUnitExponent"]),
            uptime_ns: decode(&step["uptimeNs"]),
        });
        compare(
            &json!(watts),
            &step["expectedWatts"],
            step["label"].as_str().unwrap(),
        );
    }
}

#[test]
fn autoco_replay() {
    let fixture = read(include_str!(
        "../../../../protocol/replay/autoco_replay.json"
    ));
    for scenario in fixture["scenarios"].as_array().unwrap() {
        let mut machine = AutoCoStateMachine::new(decode(&scenario["initialState"]));
        let actions = scenario["actions"].as_array().unwrap();
        let expected = scenario["expectedStatesAfterAction"].as_array().unwrap();
        assert_eq!(actions.len(), expected.len());
        for (index, (action, expected)) in actions.iter().zip(expected).enumerate() {
            let mut bool_result = None;
            let mut regression = None;
            let kind = action["kind"].as_str().unwrap();
            match kind {
                "start" => {
                    bool_result = Some(
                        machine.start(
                            decode(&action["mode"]),
                            decode(&action["bootID"]),
                            decode::<Option<bool>>(&action["perCcd"]).unwrap_or_default(),
                            decode::<Option<Vec<_>>>(&action["fmaxTargets"]).unwrap_or_default(),
                            decode::<Option<bool>>(&action["includeCombinedVerify"])
                                .unwrap_or_default(),
                        ),
                    )
                }
                "passBaseline" => machine.pass_baseline(decode(&action["stepResult"])),
                "passSingleCore" => machine.pass_single_core(),
                "passCandidate" => {
                    let result = decode(&action["stepResult"]);
                    regression = Some(machine.has_throughput_regression(&result));
                    machine.pass_candidate(result);
                }
                "passCombinedVerify" => machine
                    .pass_combined_verify(decode(&action["stepResult"]), decode(&action["passed"])),
                "recordFmaxPoint" => machine.record_fmax_point(decode(&action["fmaxPoint"])),
                "skipFmaxPoint" => machine.skip_current_fmax_point(),
                "abort" => machine.abort(decode::<String>(&action["reason"])),
                "recoverAfterReboot" => {
                    bool_result =
                        Some(machine.recover_after_reboot(action["bootID"].as_str().unwrap()))
                }
                "dismiss" => machine.dismiss(),
                "clearRecoveryHold" => machine.clear_recovery_hold(),
                kind => panic!("unknown Auto-CO action {kind}"),
            }
            let path = format!("{}[{index}].{kind}", scenario["name"]);
            assert_eq!(
                bool_result,
                action["expectedBoolResult"].as_bool(),
                "{path}"
            );
            assert_eq!(
                regression,
                action["expectedThroughputRegression"].as_bool(),
                "{path}"
            );
            compare(
                &serde_json::to_value(machine.state()).unwrap(),
                expected,
                &path,
            );
        }
    }
}

#[test]
fn manual_fuse_and_emergency_switch_at_the_exact_thresholds() {
    use FanControlAction::Set;

    for (cpu, gpu, targets, reason, fuse) in [
        (91.999_999, 87.999_999, 2200, "manual fixed RPM", false),
        (92.0, 87.999_999, 5000, "manual thermal fuse", true),
        (91.999_999, 88.0, 5000, "manual thermal fuse", true),
        (95.999_999, 93.999_999, 5000, "manual thermal fuse", true),
        (96.0, 93.999_999, 5500, "emergency max RPM", true),
        (95.999_999, 94.0, 5500, "emergency max RPM", true),
    ] {
        let mut controller = ThermalController::default();
        controller.configure(&ScenarioProfile::smart(), FanLimits::REFERENCE);
        controller.set_manual_fan(FanRPM::new(2200, 2200), None, 0.0, UnixMillis::Integer(0));
        let mut decision = None;
        for now in [1.0, 2.0, 3.0] {
            decision = Some(controller.step(ThermalSample {
                now,
                ec_cpu_c: Some(cpu),
                ec_gpu_c: Some(gpu),
                ..ThermalSample::default()
            }));
        }
        let decision = decision.unwrap();
        assert_eq!(decision.action, Set);
        assert_eq!(
            decision.targets,
            FanRPM::new(targets, targets),
            "{cpu}/{gpu}"
        );
        assert_eq!(decision.reason, reason, "{cpu}/{gpu}");
        assert_eq!(decision.thermal_fuse_active, fuse, "{cpu}/{gpu}");
    }
}
