#ifndef THINKBOOK_NVRM_RUSD_H
#define THINKBOOK_NVRM_RUSD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define TB_NVRM_RUSD_MAX_PROC_ENTRIES 32u
#define TB_NVRM_RUSD_SIZE_RM610 3152u
#define TB_NVRM_RUSD_SIZE_RM620 3184u

typedef struct tb_nvrm_rusd_client tb_nvrm_rusd_client_t;

typedef struct tb_nvrm_gpu_proc_entry {
    uint32_t pid;
    uint32_t gpuUtilPct;
    uint32_t memUtilPct;
    uint32_t encUtilPct;
    uint32_t decUtilPct;
} tb_nvrm_gpu_proc_entry_t;

typedef struct tb_nvrm_gpu_proc_snapshot {
    uint64_t timestamp;
    uint32_t count;
    tb_nvrm_gpu_proc_entry_t entries[TB_NVRM_RUSD_MAX_PROC_ENTRIES];
} tb_nvrm_gpu_proc_snapshot_t;

bool tb_nvrm_rusd_parse_proc_util_buffer(const uint8_t *buf, size_t len, uint32_t layoutShiftBytes,
                                         tb_nvrm_gpu_proc_snapshot_t *outSnapshot);
bool tb_nvrm_rusd_read_proc_util(tb_nvrm_rusd_client_t *client, tb_nvrm_gpu_proc_snapshot_t *outSnapshot);

typedef struct tb_nvrm_rusd_sample {
    uint32_t validMask;
    uint32_t layoutShiftBytes; /* 0 for RM610 (3152B), 32 for RM620 (3184B) */
    uint64_t mappedBytes;

    /* Producer timestamps for staleness / freeze detection */
    uint64_t tempTimestamp;
    uint64_t memTempTimestamp;
    uint64_t avgPowerTimestamp;
    uint64_t instPowerTimestamp;
    uint64_t powerLimitTimestamp;
    uint64_t pstateTimestamp;
    uint64_t utilTimestamp;
    uint64_t clockTimestamp;
    uint64_t throttleTimestamp;
    uint64_t vramTimestamp;

    /* Parsed telemetry values */
    double gpuTempC;          /* validMask bit 0 */
    double memoryTempC;       /* validMask bit 1 */
    double avgPowerW;         /* validMask bit 2 */
    double instPowerW;        /* validMask bit 3 */
    double powerLimitW;       /* validMask bit 4 (enforcedmW / 1000.0) */
    int32_t pstate;           /* validMask bit 5 (decoded 0..15 from bitmask) */
    uint32_t gpuUtilPct;      /* validMask bit 6 */
    uint32_t memoryUtilPct;   /* validMask bit 6 */
    uint32_t nvencUtilPct;    /* validMask bit 6 */
    uint32_t nvdecUtilPct;    /* validMask bit 6 */
    uint32_t graphicsClockMHz;       /* validMask bit 7 */
    uint32_t graphicsTargetClockMHz; /* validMask bit 7 */
    uint32_t memoryClockMHz;         /* validMask bit 7 */
    uint32_t memoryTargetClockMHz;   /* validMask bit 7 */
    uint32_t videoClockMHz;          /* validMask bit 7 */
    uint32_t videoTargetClockMHz;    /* validMask bit 7 */
    uint32_t throttleReasons;        /* validMask bit 8 */
    uint64_t vramTotalBytes;         /* validMask bit 9 */
    uint64_t vramFreeBytes;          /* validMask bit 9 */
    uint32_t fanRPM;                 /* validMask bit 10 (if GPU-owned fan exists) */
} tb_nvrm_rusd_sample_t;

enum {
    TB_NVRM_VALID_GPU_TEMP    = (1u << 0),
    TB_NVRM_VALID_MEM_TEMP    = (1u << 1),
    TB_NVRM_VALID_AVG_POWER   = (1u << 2),
    TB_NVRM_VALID_INST_POWER  = (1u << 3),
    TB_NVRM_VALID_POWER_LIMIT = (1u << 4),
    TB_NVRM_VALID_PSTATE      = (1u << 5),
    TB_NVRM_VALID_UTIL        = (1u << 6),
    TB_NVRM_VALID_CLOCKS      = (1u << 7),
    TB_NVRM_VALID_THROTTLE    = (1u << 8),
    TB_NVRM_VALID_VRAM        = (1u << 9),
    TB_NVRM_VALID_FAN         = (1u << 10),
};

typedef struct tb_nvrm_tgp_status {
    bool present;
    int32_t enable;
    int32_t state;
    int32_t ac;
    int32_t lastStatus;
    int32_t applies;
} tb_nvrm_tgp_status_t;

/* Opens persistent read-only RM_USER_SHARED_DATA mapping for GPU index (0). Returns NULL on failure. */
tb_nvrm_rusd_client_t *tb_nvrm_rusd_open(uint32_t gpuIndex, uint32_t *outRmStatus);

/* Reads the currently mapped RUSD shared memory with NVIDIA sequence-lock verification. */
bool tb_nvrm_rusd_read(tb_nvrm_rusd_client_t *client, tb_nvrm_rusd_sample_t *outSample);

/* Unmaps and releases all RM handles and IOKit connections cleanly (safe to call with NULL). */
void tb_nvrm_rusd_close(tb_nvrm_rusd_client_t *client);

/* Pure parser over a caller-provided RUSD snapshot buffer (used by both live reader and unit tests). */
bool tb_nvrm_rusd_parse_buffer(const uint8_t *buf, size_t len, uint32_t preferredShift, tb_nvrm_rusd_sample_t *outSample);

/* Reads NullMoth notebook TGP sysctls (debug.nvrm_tgp_*). */
void tb_nvrm_read_tgp_status(tb_nvrm_tgp_status_t *outStatus);

/* Reads NVAccel IORegistry inUseVidMemoryBytes (returns true if available). */
bool tb_nvrm_read_nvaccel_vram_used(uint64_t *outInUseBytes);

#ifdef __cplusplus
}
#endif

#endif /* THINKBOOK_NVRM_RUSD_H */
