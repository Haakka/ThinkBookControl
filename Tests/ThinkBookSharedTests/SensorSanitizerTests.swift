import ThinkBookShared
import Testing

@Suite struct SensorSanitizerTests {
    @Test func gpuPowerAcceptsCoherentStepsAndValidatesLimitIndependently() {
        var sanitizer = SensorSanitizer()
        #expect(sanitizer.sanitizeGpuPower(15) == 15)
        #expect(sanitizer.sanitizeGpuPower(95) == 95)
        #expect(sanitizer.sanitizeGpuPower(180) == 180)
        #expect(sanitizer.sanitizeGpuPower(0) == 0)
        #expect(sanitizer.sanitizeGpuPower(nil) == nil)
        for value in [-0.001, 180.001, .nan, .infinity, -.infinity] {
            #expect(sanitizer.sanitizeGpuPower(value) == nil)
        }
        #expect(sanitizer.sanitizeGpuPowerLimit(1) == 1)
        #expect(sanitizer.sanitizeGpuPowerLimit(115) == 115)
        #expect(sanitizer.sanitizeGpuPowerLimit(250) == 250)
        #expect(sanitizer.sanitizeGpuPowerLimit(0) == nil)
        #expect(sanitizer.sanitizeGpuPowerLimit(251) == nil)
        #expect(sanitizer.sanitizeGpuPowerLimit(.nan) == nil)
        #expect(sanitizer.sanitizeGpuPowerLimit(.infinity) == nil)
        #expect(sanitizer.sensorGlitchesRejected == 9)
    }

    @Test func gpuMemoryHasIndependentJumpHistoryAndResets() {
        var sanitizer = SensorSanitizer()
        #expect(sanitizer.sanitizeNvrmGPU(52) == 52)
        #expect(sanitizer.sanitizeGpuMemoryTemperature(72) == 72)
        #expect(sanitizer.sanitizeGpuMemoryTemperature(99) == 72)
        #expect(sanitizer.sanitizeNvrmGPU(55) == 55)
        #expect(sanitizer.sanitizeGpuMemoryTemperature(100) == 100)
        #expect(sanitizer.sanitizeGpuMemoryTemperature(126) == nil)
        #expect(sanitizer.sanitizeGpuMemoryTemperature(0) == nil)
        #expect(sanitizer.sanitizeGpuMemoryTemperature(.nan) == nil)
        sanitizer.reset()
        #expect(sanitizer.sanitizeGpuMemoryTemperature(5) == 5)
        sanitizer.reset()
        #expect(sanitizer.sanitizeGpuMemoryTemperature(125) == 125)
        #expect(sanitizer.sensorGlitchesRejected == 4)
    }

    @Test func gpuUtilizationClockAndVramValidateBoundsWithoutClamping() {
        var sanitizer = SensorSanitizer()
        #expect(sanitizer.sanitizeGpuUtilization(0) == 0)
        #expect(sanitizer.sanitizeGpuUtilization(100) == 100)
        #expect(sanitizer.sanitizeGpuUtilization(-1) == nil)
        #expect(sanitizer.sanitizeGpuUtilization(101) == nil)
        #expect(sanitizer.sanitizeGpuClock(0) == 0)
        #expect(sanitizer.sanitizeGpuClock(50_000) == 50_000)
        #expect(sanitizer.sanitizeGpuClock(-1) == nil)
        #expect(sanitizer.sanitizeGpuClock(50_001) == nil)
        let total: UInt64 = 8 * 1024 * 1024 * 1024
        let vram = sanitizer.sanitizeGpuVram(totalBytes: total, freeBytes: total / 2)
        #expect(vram?.totalBytes == total)
        #expect(vram?.usedBytes == total / 2)
        #expect(sanitizer.sanitizeGpuVram(totalBytes: total, freeBytes: total)?.usedBytes == 0)
        #expect(sanitizer.sanitizeGpuVram(totalBytes: total, freeBytes: 0)?.usedBytes == total)
        #expect(sanitizer.sanitizeGpuVram(totalBytes: 0, freeBytes: 0) == nil)
        #expect(sanitizer.sanitizeGpuVram(totalBytes: total, freeBytes: total + 1) == nil)
        #expect(sanitizer.sensorGlitchesRejected == 6)
    }

    @Test func rejectsPhysicalOutliersAndCountsChannels() {
        var sanitizer = SensorSanitizer()
        let ec = sanitizer.sanitizeEC(.init(cpuC: 255, gpuC: -5, skinC: 91, fan1RPM: 65535, fan2RPM: -1))
        #expect(ec == .init())
        #expect(sanitizer.sanitizeNvrmGPU(255) == nil)
        #expect(sanitizer.sanitizeRapl(240) == nil)
        #expect(sanitizer.sensorGlitchesRejected == 6)
        #expect(sanitizer.raplGlitchesRejected == 1)

        let limits = SensorSanitizer.ECReading(cpuC: 125, gpuC: 5, skinC: 90, fan1RPM: 8000, fan2RPM: 0)
        #expect(sanitizer.sanitizeEC(limits) == limits)
        #expect(sanitizer.sanitizeRapl(180) == 180)
    }

    @Test func holdsOneSpikeAndAcceptsAConfirmedStepImmediately() {
        var sanitizer = SensorSanitizer()
        let baseline = SensorSanitizer.ECReading(cpuC: 55, gpuC: 50, skinC: 40, fan1RPM: 2000, fan2RPM: 2100)
        for _ in 0..<3 { #expect(sanitizer.sanitizeEC(baseline) == baseline) }
        let spike = SensorSanitizer.ECReading(cpuC: 99, gpuC: 83, skinC: 65, fan1RPM: 5000, fan2RPM: 5100)
        #expect(sanitizer.sanitizeEC(spike) == baseline)
        #expect(sanitizer.sanitizeEC(baseline) == baseline)
        #expect(sanitizer.sanitizeEC(spike) == baseline)
        #expect(sanitizer.sanitizeEC(spike) == spike)
        #expect(sanitizer.sensorGlitchesRejected == 10)

        #expect(sanitizer.sanitizeRapl(35) == 35)
        #expect(sanitizer.sanitizeRapl(125) == 35)
        #expect(sanitizer.sanitizeRapl(130) == 130)
        #expect(sanitizer.raplGlitchesRejected == 1)
    }

    @Test func oneOutOfRangeEcSweepHoldsTheLeaseAndTheSecondYieldsIt() {
        var sanitizer = SensorSanitizer()
        var thermal = ThermalController()
        let good = SensorSanitizer.ECReading(cpuC: 65, gpuC: 55, fan1RPM: 2200, fan2RPM: 2300)
        func sample(_ reading: SensorSanitizer.ECReading, at time: Double) -> ThermalSample {
            .init(now: time, ecCpuC: reading.cpuC, ecGpuC: reading.gpuC,
                  measuredRPM: (reading.fan1RPM, reading.fan2RPM))
        }
        for time in 1...3 {
            _ = thermal.step(sample(sanitizer.sanitizeEC(good), at: Double(time)))
        }

        let held = sanitizer.sanitizeEC(.init(cpuC: 255, gpuC: 55, fan1RPM: 65535, fan2RPM: 2300))
        #expect(held == good)
        #expect(thermal.step(sample(held, at: 4)).action == .set)
        #expect(sanitizer.sensorGlitchesRejected == 2)

        let rejected = sanitizer.sanitizeEC(.init(cpuC: 0, gpuC: 55, fan1RPM: 65535, fan2RPM: 2300))
        #expect(rejected == .init(gpuC: 55, fan2RPM: 2300))
        #expect(thermal.step(sample(rejected, at: 5)).action == .releaseAuto)
        #expect(sanitizer.sensorGlitchesRejected == 4)

        #expect(sanitizer.sanitizeEC(good) == good)
        #expect(sanitizer.sanitizeEC(.init(cpuC: 255, gpuC: 55, fan1RPM: 65535, fan2RPM: 2300)) == good)
    }

    @Test func filtersGpuIndependentlyAndRequiresTheSameDirection() {
        var sanitizer = SensorSanitizer()
        #expect(sanitizer.sanitizeEC(.init(gpuC: 55)).gpuC == 55)
        #expect(sanitizer.sanitizeNvrmGPU(75) == 75)
        #expect(sanitizer.sanitizeEC(.init(gpuC: 85)).gpuC == 55)
        #expect(sanitizer.sanitizeEC(.init(gpuC: 30)).gpuC == 55)
        #expect(sanitizer.sanitizeNvrmGPU(96) == 75)
        #expect(sanitizer.sanitizeNvrmGPU(97) == 97)
        #expect(sanitizer.sanitizeEC(.init(gpuC: 32)).gpuC == 32)
        #expect(sanitizer.sensorGlitchesRejected == 3)
    }

    @Test func wakeClearsHistoryAndPendingSpikesButPreservesDiagnostics() {
        var sanitizer = SensorSanitizer()
        #expect(sanitizer.sanitizeNvrmGPU(50) == 50)
        #expect(sanitizer.sanitizeRapl(25) == 25)
        #expect(sanitizer.sanitizeNvrmGPU(90) == 50)
        #expect(sanitizer.sanitizeRapl(125) == 25)
        sanitizer.reset()
        #expect(sanitizer.sanitizeNvrmGPU(98) == 98)
        #expect(sanitizer.sanitizeRapl(150) == 150)
        #expect(sanitizer.sensorGlitchesRejected == 1)
        #expect(sanitizer.raplGlitchesRejected == 1)
    }
}
