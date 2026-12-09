#ifndef THINKBOOK_SMU_ABI_H
#define THINKBOOK_SMU_ABI_H

#ifdef __cplusplus
extern "C" {
#endif

enum {
    kTBSMUConnSmu  = 0,
    kTBSMUConnRapl = 1,
};

enum {
    kTBSMURead     = 0,
    kTBSMUWrite    = 1,
    kTBSMUReadRapl = 2,
    kTBSMUCount    = 3,
};

/* Scalar outputs for kTBSMUReadRapl:
 *   [0] = pwrUnit   (MSR 0xC0010299: AMD RAPL power/energy/time units)
 *   [1] = pkgEnergy (MSR 0xC001029B: AMD package energy status counter)
 *   [2] = uptimeNs  (monotonic kernel uptime in nanoseconds)
 */
#define kTBSMURaplOutputCount 3u

#ifdef __cplusplus
}
#endif

#endif /* THINKBOOK_SMU_ABI_H */
