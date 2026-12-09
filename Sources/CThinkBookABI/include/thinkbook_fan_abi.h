#ifndef THINKBOOK_FAN_ABI_H
#define THINKBOOK_FAN_ABI_H

#ifdef KERNEL
#include <libkern/OSTypes.h>
#include <stdint.h>
#else
#include <stddef.h>
#include <stdint.h>
#endif

#ifdef __cplusplus
extern "C" {
#endif

#define THINKBOOK_FAN_ABI_VERSION 2u
#define THINKBOOK_FAN_CONN_V2 2u
#define THINKBOOK_FAN_VALUE_COUNT 13u

#define THINKBOOK_FAN_LEASE_MIN_MS 2000u
#define THINKBOOK_FAN_LEASE_MAX_MS 15000u
#define THINKBOOK_FAN_RPM_STEP 100u

enum {
    kThinkBookSelGetSnapshot   = 0,
    kThinkBookSelGetLimits     = 1,
    kThinkBookSelSetFanTargets = 2,
    kThinkBookSelReleaseAuto   = 3,
    kThinkBookSelCount         = 4,
};

enum {
    kValFan1Rpm          = 0,  /* 0x04030001 */
    kValFan2Rpm          = 1,  /* 0x04030002 */
    kValFullSpeed        = 2,  /* 0x04020000 */
    kValEcCpuSkinTemp    = 3,  /* 0x05010000 EC0.CPUS */
    kValEcCpuTemp        = 4,  /* 0x05040000 EC0.CPUT */
    kValEcGpuTemp        = 5,  /* 0x05050000 EC0.GPUT */
    kValCpuSplW          = 6,  /* 0x01020000 EC0.CCP1 */
    kValCpuSpptW         = 7,  /* 0x01010000 EC0.F5E0 */
    kValCpuFpptW         = 8,  /* 0x01030000 EC0.ADCP */
    kValCpuTempLimitC    = 9,  /* 0x01040000 EC0.F5E2 */
    kValGpuCtgpW         = 10, /* 0x02020000 EC0.GPL2 */
    kValGpuDynBoostW     = 11, /* 0x02010000 EC0.GPL1 */
    kValCpuCrossSplW     = 12, /* 0x01060000 EC0.CCP2 */
};

enum {
    kFanStateOwned            = (1u << 0),
    kFanStateRestorePending   = (1u << 1),
    kFanStateOffline          = (1u << 2),
    kFanStateAdminRevoked     = (1u << 3),
    kFanStateFullSpeedBlocked = (1u << 4),
};

typedef struct ThinkBookSnapshotV2 {
    uint32_t abiVersion;
    uint32_t structBytes;
    uint64_t sampleStartNs;
    uint64_t sampleEndNs;
    uint64_t restoreCount;
    uint32_t validMask;
    uint32_t stateFlags;
    uint32_t leaseRemainingMs;
    uint32_t restoreErrorMask;
    uint32_t values[THINKBOOK_FAN_VALUE_COUNT];
    uint32_t reserved;
} ThinkBookSnapshotV2;

typedef struct ThinkBookLimitsV2 {
    uint32_t abiVersion;
    uint32_t structBytes;
    uint32_t fanID[2];
    uint32_t minRPM[2];
    uint32_t maxRPM[2];
    uint32_t presentMask;
    uint32_t wqa9Flags[THINKBOOK_FAN_VALUE_COUNT];
} ThinkBookLimitsV2;

typedef struct ThinkBookSetTargetsV2 {
    uint32_t fan1RPM;
    uint32_t fan2RPM;
    uint32_t leaseMs;
    uint32_t reserved;
} ThinkBookSetTargetsV2;

#ifdef __cplusplus
static_assert(sizeof(ThinkBookSnapshotV2) == 104, "SnapshotV2 size mismatch");
static_assert(sizeof(ThinkBookLimitsV2) == 88, "LimitsV2 size mismatch");
static_assert(sizeof(ThinkBookSetTargetsV2) == 16, "SetTargetsV2 size mismatch");
#else
_Static_assert(sizeof(ThinkBookSnapshotV2) == 104, "SnapshotV2 size mismatch");
_Static_assert(sizeof(ThinkBookLimitsV2) == 88, "LimitsV2 size mismatch");
_Static_assert(sizeof(ThinkBookSetTargetsV2) == 16, "SetTargetsV2 size mismatch");
#endif

#ifdef __cplusplus
}
#endif

#endif /* THINKBOOK_FAN_ABI_H */
