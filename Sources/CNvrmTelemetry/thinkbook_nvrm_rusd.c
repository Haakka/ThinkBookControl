#include "thinkbook_nvrm_rusd.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>
#include <unistd.h>

/* NullMoth NVRMUserClient / NVAccel IOKit contract */
#define TB_NVACCEL_OPEN_CTL  0x4E560000u
#define TB_NVRM_OPEN_CTL     0u
#define TB_NVRM_SEL_ESC      1u
#define TB_NVRM_SEL_BINDFD   3u

/* NVIDIA RM escape IDs (MIT open-gpu-kernel-modules nv_escape.h) */
#define TB_NV_ESC_RM_FREE          0x29u
#define TB_NV_ESC_RM_CONTROL       0x2Au
#define TB_NV_ESC_RM_ALLOC         0x2Bu
#define TB_NV_ESC_RM_MAP_MEMORY    0x4Eu
#define TB_NV_ESC_RM_UNMAP_MEMORY  0x4Fu

/* RM class & control constants */
#define TB_NV01_ROOT_CLIENT        0x00000041u
#define TB_NV01_DEVICE_0           0x00000080u
#define TB_NV20_SUBDEVICE_0        0x00002080u
#define TB_RM_USER_SHARED_DATA     0x000000DEu

#define TB_NV0000_CTRL_CMD_GPU_GET_ATTACHED_IDS 0x00000201u
#define TB_NV0000_CTRL_CMD_GPU_GET_ID_INFO_V2   0x00000205u
#define TB_NV0000_GPU_MAX_ATTACHED              32u
#define TB_NV0000_GPU_INVALID_ID                0xFFFFFFFFu

#define TB_NV_OK                   0x00000000u
#define TB_NV_ERR_INVALID_LIMIT    0x0000002Eu
#define TB_NVOS33_FLAGS_READ_ONLY  0x00000001u

/* RUSD polling bits (cl00de.h) */
#define TB_RUSD_POLL_CLOCK         0x01ULL
#define TB_RUSD_POLL_PERF          0x02ULL
#define TB_RUSD_POLL_MEMORY        0x04ULL
#define TB_RUSD_POLL_POWER         0x08ULL
#define TB_RUSD_POLL_THERMAL       0x10ULL
#define TB_RUSD_POLL_PROC_UTIL     0x80ULL
#define TB_RUSD_POLL_FAN           0x40ULL

#define TB_RUSD_TS_INVALID         0ULL
#define TB_RUSD_TS_WRITING         UINT64_MAX
#define TB_RUSD_SEQ_START          0xFF00000000000000ULL

/* Exact verified x86_64 RM ABI structs */
typedef struct {
    uint32_t hRoot;
    uint32_t hObjectParent;
    uint32_t hObjectOld;
    uint32_t status;
} tb_nvos00_t;

typedef struct {
    uint32_t hRoot;
    uint32_t hObjectParent;
    uint32_t hObjectNew;
    uint32_t hClass;
    uint64_t pAllocParms;
    uint32_t paramsSize;
    uint32_t status;
} tb_nvos21_t;

typedef struct {
    uint32_t hClient;
    uint32_t hObject;
    uint32_t cmd;
    uint32_t flags;
    uint64_t params;
    uint32_t paramsSize;
    uint32_t status;
} tb_nvos54_t;

typedef struct {
    uint32_t hClient;
    uint32_t hDevice;
    uint32_t hMemory;
    uint32_t pad0;
    uint64_t offset;
    uint64_t length;
    uint64_t pLinearAddress;
    uint32_t status;
    uint32_t flags;
    int32_t fd;
    int32_t pad1;
} tb_nvos33_with_fd_t;

typedef struct {
    uint32_t hClient;
    uint32_t hDevice;
    uint32_t hMemory;
    uint32_t pad0;
    uint64_t pLinearAddress;
    uint32_t status;
    uint32_t flags;
} tb_nvos34_t;

typedef struct {
    uint32_t gpuIds[TB_NV0000_GPU_MAX_ATTACHED];
} tb_attached_ids_t;

typedef struct {
    uint32_t gpuId;
    uint32_t gpuFlags;
    uint32_t deviceInstance;
    uint32_t subDeviceInstance;
    int32_t numaId;
    uint32_t sriovStatus;
    uint32_t boardId;
    uint32_t gpuInstance;
} tb_gpu_id_info_v2_t;

typedef struct {
    uint32_t deviceId;
    uint32_t hClientShare;
    uint32_t hTargetClient;
    uint32_t hTargetDevice;
    uint32_t flags;
    uint32_t pad0;
    uint64_t vaSpaceSize;
    uint64_t vaStartInternal;
    uint64_t vaLimitInternal;
    uint32_t vaMode;
    uint32_t pad1;
} tb_nv0080_alloc_t;

typedef struct {
    uint32_t subDeviceId;
} tb_nv2080_alloc_t;

typedef struct {
    uint64_t polledDataMask;
} tb_nv00de_alloc_t;

_Static_assert(sizeof(tb_nvos00_t) == 16, "NVOS00 size mismatch");
_Static_assert(sizeof(tb_nvos21_t) == 32, "NVOS21 size mismatch");
_Static_assert(sizeof(tb_nvos54_t) == 32, "NVOS54 size mismatch");
_Static_assert(sizeof(tb_nvos33_with_fd_t) == 56, "NVOS33_FD size mismatch");
_Static_assert(sizeof(tb_nvos34_t) == 32, "NVOS34 size mismatch");
_Static_assert(sizeof(tb_attached_ids_t) == 128, "ATTACHED_IDS size mismatch");
_Static_assert(sizeof(tb_gpu_id_info_v2_t) == 32, "ID_INFO_V2 size mismatch");
_Static_assert(sizeof(tb_nv0080_alloc_t) == 56, "NV0080 size mismatch");
_Static_assert(sizeof(tb_nv2080_alloc_t) == 4, "NV2080 size mismatch");

struct tb_nvrm_rusd_client {
    io_connect_t ctlConn;
    int ctlFd;
    io_connect_t mapConn;
    int mapFd;
    uint32_t hClient;
    uint32_t hDevice;
    uint32_t hSub;
    uint32_t hRusd;
    uint64_t stubLinearAddress;
    mach_vm_address_t mappedAddr;
    mach_vm_size_t mappedSize;
    size_t requestedSize;
    uint32_t layoutShiftBytes;
};

static bool open_ctl_conn(io_connect_t *outConn, int *outFd) {
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("NVAccel"));
    io_connect_t conn = 0;
    kern_return_t kr = kIOReturnError;

    if (svc != 0) {
        kr = IOServiceOpen(svc, mach_task_self(), TB_NVACCEL_OPEN_CTL, &conn);
        IOObjectRelease(svc);
    }
    if (kr != KERN_SUCCESS || conn == 0) {
        conn = 0;
        svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("NVRM"));
        if (svc != 0) {
            kr = IOServiceOpen(svc, mach_task_self(), TB_NVRM_OPEN_CTL, &conn);
            IOObjectRelease(svc);
        }
    }
    if (kr != KERN_SUCCESS || conn == 0) {
        return false;
    }

    int fd = open("/dev/null", O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        IOServiceClose(conn);
        return false;
    }
    uint64_t in = (uint64_t)fd;
    IOConnectCallScalarMethod(conn, TB_NVRM_SEL_BINDFD, &in, 1, NULL, NULL);
    *outConn = conn;
    *outFd = fd;
    return true;
}

static bool rm_escape(io_connect_t conn, uint32_t esc, void *data, size_t size) {
    uint64_t in = esc;
    size_t outSize = size;
    kern_return_t kr = IOConnectCallMethod(conn, TB_NVRM_SEL_ESC, &in, 1, data, size, NULL, NULL, data, &outSize);
    return kr == KERN_SUCCESS;
}

static uint32_t rm_alloc(io_connect_t conn, uint32_t hRoot, uint32_t hParent,
                         uint32_t hNew, uint32_t hClass, void *params, uint32_t paramsSize,
                         uint32_t *outHandle) {
    tb_nvos21_t p;
    memset(&p, 0, sizeof(p));
    p.hRoot = hRoot;
    p.hObjectParent = hParent;
    p.hObjectNew = hNew;
    p.hClass = hClass;
    p.pAllocParms = (uint64_t)(uintptr_t)params;
    p.paramsSize = paramsSize;
    if (!rm_escape(conn, TB_NV_ESC_RM_ALLOC, &p, sizeof(p))) {
        return 0xFFFFFFFFu;
    }
    if (outHandle) {
        *outHandle = p.hObjectNew;
    }
    return p.status;
}

static uint32_t rm_control(io_connect_t conn, uint32_t hClient, uint32_t hObject,
                           uint32_t cmd, void *params, uint32_t paramsSize) {
    tb_nvos54_t p;
    memset(&p, 0, sizeof(p));
    p.hClient = hClient;
    p.hObject = hObject;
    p.cmd = cmd;
    p.params = (uint64_t)(uintptr_t)params;
    p.paramsSize = paramsSize;
    if (!rm_escape(conn, TB_NV_ESC_RM_CONTROL, &p, sizeof(p))) {
        return 0xFFFFFFFFu;
    }
    return p.status;
}

static void rm_free(io_connect_t conn, uint32_t hRoot, uint32_t hParent, uint32_t hObj) {
    if (!conn || !hObj) return;
    tb_nvos00_t p;
    memset(&p, 0, sizeof(p));
    p.hRoot = hRoot;
    p.hObjectParent = hParent;
    p.hObjectOld = hObj;
    (void)rm_escape(conn, TB_NV_ESC_RM_FREE, &p, sizeof(p));
}

static inline bool rusd_ts_valid(uint64_t ts) {
    if (ts == TB_RUSD_TS_INVALID || ts == TB_RUSD_TS_WRITING) {
        return false;
    }
    if (ts >= TB_RUSD_SEQ_START) {
        return (ts & 1ULL) == 0ULL;
    }
    return true;
}

static inline uint64_t load_u64_unaligned(const uint8_t *ptr) {
    uint64_t v = 0;
    memcpy(&v, ptr, sizeof(v));
    return v;
}

static inline uint32_t load_u32_unaligned(const uint8_t *ptr) {
    uint32_t v = 0;
    memcpy(&v, ptr, sizeof(v));
    return v;
}

static inline int32_t load_i32_unaligned(const uint8_t *ptr) {
    int32_t v = 0;
    memcpy(&v, ptr, sizeof(v));
    return v;
}

/* Lock-free sequence-checked copy of a single RUSD block [offset .. offset + blockSize). */
static bool read_rusd_block(const uint8_t *base, size_t totalLen, size_t offset,
                            void *dst, size_t blockSize, uint64_t *outTs) {
    if (!base || !dst || blockSize < sizeof(uint64_t) || offset > totalLen || blockSize > totalLen - offset) {
        return false;
    }
    const volatile uint64_t *tsPtr = (const volatile uint64_t *)(base + offset);
    for (int attempt = 0; attempt < 8; attempt++) {
        uint64_t ts1 = *tsPtr;
        atomic_thread_fence(memory_order_acquire);
        if (!rusd_ts_valid(ts1)) {
            if (ts1 == TB_RUSD_TS_INVALID) {
                return false;
            }
            continue;
        }
        memcpy(dst, base + offset, blockSize);
        atomic_thread_fence(memory_order_acquire);
        uint64_t ts2 = *tsPtr;
        if (ts1 == ts2) {
            if (outTs) *outTs = ts1;
            return true;
        }
    }
    return false;
}

/* Verify plausible live timestamp range for power blocks (polled timestamps are < RUSD_SEQ_START). */
static bool plausible_polled_ts(uint64_t ts) {
    return ts != TB_RUSD_TS_INVALID && ts != TB_RUSD_TS_WRITING && ts < TB_RUSD_SEQ_START;
}

static uint32_t proc_util_pct(uint32_t raw) {
    if (raw == 0) return 0;
    if (raw >= 10000) return 100;
    uint32_t rounded = (raw + 50) / 100;
    return rounded ? rounded : 1;
}

static uint32_t max_util(uint32_t a, uint32_t b) { return a > b ? a : b; }

static uint32_t proc_peak(const tb_nvrm_gpu_proc_entry_t *e) {
    return max_util(max_util(e->gpuUtilPct, e->memUtilPct), max_util(e->encUtilPct, e->decUtilPct));
}

static int compare_proc_usage(const void *a, const void *b) {
    return (int)proc_peak(b) - (int)proc_peak(a);
}

bool tb_nvrm_rusd_parse_proc_util_buffer(const uint8_t *buf, size_t len, uint32_t layoutShiftBytes,
                                         tb_nvrm_gpu_proc_snapshot_t *out) {
    enum { fb, gr, nvenc, nvdec, nvjpg, nvofa, engineCount };
    enum { sampleCount = 5, sampleBytes = 104, engineBytes = 16 };
    _Static_assert(sampleCount * engineCount <= TB_NVRM_RUSD_MAX_PROC_ENTRIES, "proc snapshot capacity");
    uint8_t block[8 + sampleCount * sampleBytes];
    uint64_t timestamp;
    if (!out || (layoutShiftBytes != 0 && layoutShiftBytes != 32) ||
        !read_rusd_block(buf, len, 2624u + layoutShiftBytes, block, sizeof(block), &timestamp) ||
        !plausible_polled_ts(timestamp)) {
        return false;
    }

    *out = (tb_nvrm_gpu_proc_snapshot_t){ .timestamp = timestamp };
    // Ring slots can arrive out of order. Each PID and engine has its own latest reading.
    struct {
        uint64_t timestamp;
        uint32_t pct;
    } latest[TB_NVRM_RUSD_MAX_PROC_ENTRIES][engineCount] = {0};
    for (unsigned slot = 0; slot < sampleCount; slot++) {
        const uint8_t *sample = block + 8 + slot * sampleBytes;
        uint64_t sampleTs = load_u64_unaligned(sample);
        if (!plausible_polled_ts(sampleTs)) continue;
        for (unsigned engine = 0; engine < engineCount; engine++) {
            const uint8_t *reading = sample + 8 + engine * engineBytes;
            uint32_t pid = load_u32_unaligned(reading + 8);
            if (pid == 0 || pid == UINT32_MAX) continue;
            unsigned i = 0;
            while (i < out->count && out->entries[i].pid != pid) i++;
            if (i == out->count) out->entries[out->count++].pid = pid;
            if (sampleTs > latest[i][engine].timestamp) {
                latest[i][engine].timestamp = sampleTs;
                latest[i][engine].pct = proc_util_pct(load_u32_unaligned(reading));
            }
        }
    }
    for (unsigned i = 0; i < out->count; i++) {
        tb_nvrm_gpu_proc_entry_t *entry = &out->entries[i];
        entry->memUtilPct = latest[i][fb].pct;
        entry->gpuUtilPct = latest[i][gr].pct;
        entry->encUtilPct = latest[i][nvenc].pct;
        entry->decUtilPct = max_util(latest[i][nvdec].pct, max_util(latest[i][nvjpg].pct, latest[i][nvofa].pct));
    }
    qsort(out->entries, out->count, sizeof(out->entries[0]), compare_proc_usage);
    return true;
}

bool tb_nvrm_rusd_read_proc_util(tb_nvrm_rusd_client_t *client, tb_nvrm_gpu_proc_snapshot_t *out) {
    if (!client || !client->mappedAddr || client->mappedSize < client->requestedSize) return false;
    return tb_nvrm_rusd_parse_proc_util_buffer((const uint8_t *)(uintptr_t)client->mappedAddr,
                                               client->requestedSize, client->layoutShiftBytes, out);
}

bool tb_nvrm_rusd_parse_buffer(const uint8_t *buf, size_t len, uint32_t preferredShift, tb_nvrm_rusd_sample_t *out) {
    if (!buf || !out || len < TB_NVRM_RUSD_SIZE_RM610) {
        return false;
    }
    memset(out, 0, sizeof(*out));
    out->mappedBytes = (uint64_t)len;
    out->pstate = -1;

    /* 1. PMA VRAM info (offset 16, size 24: u64 ts, u64 total, u64 free) */
    uint8_t blk[80];
    uint64_t ts = 0;
    if (read_rusd_block(buf, len, 16, blk, 24, &ts)) {
        uint64_t total = load_u64_unaligned(blk + 8);
        uint64_t freeB = load_u64_unaligned(blk + 16);
        if (total > 0 && freeB <= total) {
            out->vramTimestamp = ts;
            out->vramTotalBytes = total;
            out->vramFreeBytes = freeB;
            out->validMask |= TB_NVRM_VALID_VRAM;
        }
    }

    /* 2. Public clocks (offset 72, size 40: u64 ts + 4 * {u32 targetMHz, u32 actualKHz}) */
    if (read_rusd_block(buf, len, 72, blk, 40, &ts) && plausible_polled_ts(ts)) {
        out->clockTimestamp = ts;
        out->graphicsTargetClockMHz = load_u32_unaligned(blk + 8);
        out->graphicsClockMHz = load_u32_unaligned(blk + 12) / 1000u;
        out->memoryTargetClockMHz = load_u32_unaligned(blk + 16);
        out->memoryClockMHz = load_u32_unaligned(blk + 20) / 1000u;
        out->videoTargetClockMHz = load_u32_unaligned(blk + 24);
        out->videoClockMHz = load_u32_unaligned(blk + 28) / 1000u;
        out->validMask |= TB_NVRM_VALID_CLOCKS;
    }

    /* 3. Throttle reasons (offset 112, first 12 bytes: u64 ts, u32 reasonMask) */
    if (read_rusd_block(buf, len, 112, blk, 16, &ts) && plausible_polled_ts(ts)) {
        out->throttleTimestamp = ts;
        out->throttleReasons = load_u32_unaligned(blk + 8);
        out->validMask |= TB_NVRM_VALID_THROTTLE;
    }

    /* 4. Device utilization (offset 1992, size 48: u64 ts, u32 gpu, u32 mem, 4 * {u32 busy, u32 us}) */
    if (read_rusd_block(buf, len, 1992, blk, 48, &ts) && plausible_polled_ts(ts)) {
        out->utilTimestamp = ts;
        out->gpuUtilPct = load_u32_unaligned(blk + 8);
        out->memoryUtilPct = load_u32_unaligned(blk + 12);
        out->nvencUtilPct = load_u32_unaligned(blk + 16);
        out->nvdecUtilPct = load_u32_unaligned(blk + 24);
        out->validMask |= TB_NVRM_VALID_UTIL;
    }

    /* 5. Current P-State (offset 2280, size 16: u64 ts, u32 bitmask) */
    if (read_rusd_block(buf, len, 2280, blk, 16, &ts) && plausible_polled_ts(ts)) {
        uint32_t mask = load_u32_unaligned(blk + 8);
        if (mask != 0 && (mask & (mask - 1u)) == 0) {
            out->pstateTimestamp = ts;
            out->pstate = __builtin_ctz(mask);
            out->validMask |= TB_NVRM_VALID_PSTATE;
        }
    }

    /* 6. GPU Power Limit (offset 2296, size 16: u64 ts, u32 requestedmW, u32 enforcedmW) */
    if (read_rusd_block(buf, len, 2296, blk, 16, &ts) && plausible_polled_ts(ts)) {
        uint32_t enforcedmW = load_u32_unaligned(blk + 12);
        if (enforcedmW > 0 && enforcedmW != 0xFFFFFFFFu && enforcedmW <= 1000000u) {
            out->powerLimitTimestamp = ts;
            out->powerLimitW = (double)enforcedmW / 1000.0;
            out->validMask |= TB_NVRM_VALID_POWER_LIMIT;
        }
    }

    /* 7. Temperatures[0]=GPU die (offset 2312), [1]=Memory/VRAM (offset 2328) */
    if (read_rusd_block(buf, len, 2312, blk, 16, &ts) && plausible_polled_ts(ts)) {
        int32_t rawQ8 = load_i32_unaligned(blk + 8);
        out->tempTimestamp = ts;
        out->gpuTempC = (double)rawQ8 / 256.0;
        out->validMask |= TB_NVRM_VALID_GPU_TEMP;
    }
    if (read_rusd_block(buf, len, 2328, blk, 16, &ts) && plausible_polled_ts(ts)) {
        int32_t rawQ8 = load_i32_unaligned(blk + 8);
        out->memTempTimestamp = ts;
        out->memoryTempC = (double)rawQ8 / 256.0;
        out->validMask |= TB_NVRM_VALID_MEM_TEMP;
    }

    /* 8. Post-temperature blocks: choose RM620 (+32B) vs RM610 (+0B) layout safely */
    uint32_t shifts[2] = { preferredShift, preferredShift == 32u ? 0u : 32u };
    uint32_t chosenShift = preferredShift;

    for (int s = 0; s < 2; s++) {
        uint32_t shift = shifts[s];
        size_t avgOff = 2440u + shift;
        size_t instOff = 2464u + shift;
        if (instOff + 24u > len) {
            continue;
        }
        uint64_t avgTs = 0, instTs = 0;
        uint8_t avgBlk[24], instBlk[24];
        bool hasAvg = read_rusd_block(buf, len, avgOff, avgBlk, 24, &avgTs) && plausible_polled_ts(avgTs);
        bool hasInst = read_rusd_block(buf, len, instOff, instBlk, 24, &instTs) && plausible_polled_ts(instTs);
        uint32_t avgMw = hasAvg ? load_u32_unaligned(avgBlk + 8) : 0;
        uint32_t instMw = hasInst ? load_u32_unaligned(instBlk + 8) : 0;
        bool avgPlausible = hasAvg && avgMw <= 500000u;
        bool instPlausible = hasInst && instMw <= 500000u;

        if (avgPlausible || instPlausible) {
            chosenShift = shift;
            if (avgPlausible) {
                out->avgPowerTimestamp = avgTs;
                out->avgPowerW = (double)avgMw / 1000.0;
                out->validMask |= TB_NVRM_VALID_AVG_POWER;
            }
            if (instPlausible) {
                out->instPowerTimestamp = instTs;
                out->instPowerW = (double)instMw / 1000.0;
                out->validMask |= TB_NVRM_VALID_INST_POWER;
            }
            break;
        }
    }

    out->layoutShiftBytes = chosenShift;

    /* 9. Fan cooler status (offset 2552 + shift, size 72: u64 ts, u32 rpmCurr[16]) */
    size_t fanOff = 2552u + chosenShift;
    if (fanOff + 16u <= len && read_rusd_block(buf, len, fanOff, blk, 16, &ts) && plausible_polled_ts(ts)) {
        uint32_t rpm0 = load_u32_unaligned(blk + 8);
        if (rpm0 <= 20000u) {
            out->fanRPM = rpm0;
            out->validMask |= TB_NVRM_VALID_FAN;
        }
    }

    return out->validMask != 0;
}

tb_nvrm_rusd_client_t *tb_nvrm_rusd_open(uint32_t gpuIndex, uint32_t *outRmStatus) {
    if (outRmStatus) *outRmStatus = 0;

    tb_nvrm_rusd_client_t *c = (tb_nvrm_rusd_client_t *)calloc(1, sizeof(*c));
    if (!c) return NULL;
    c->ctlFd = -1;
    c->mapFd = -1;

    if (!open_ctl_conn(&c->ctlConn, &c->ctlFd)) {
        tb_nvrm_rusd_close(c);
        return NULL;
    }

    uint32_t st = rm_alloc(c->ctlConn, 0, 0, 0, TB_NV01_ROOT_CLIENT, NULL, 0, &c->hClient);
    if (st != TB_NV_OK || c->hClient == 0) {
        if (outRmStatus) *outRmStatus = st;
        tb_nvrm_rusd_close(c);
        return NULL;
    }

    tb_attached_ids_t ids;
    memset(&ids, 0xFF, sizeof(ids));
    st = rm_control(c->ctlConn, c->hClient, c->hClient, TB_NV0000_CTRL_CMD_GPU_GET_ATTACHED_IDS, &ids, sizeof(ids));
    if (st != TB_NV_OK || gpuIndex >= TB_NV0000_GPU_MAX_ATTACHED || ids.gpuIds[gpuIndex] == TB_NV0000_GPU_INVALID_ID) {
        if (outRmStatus) *outRmStatus = st;
        tb_nvrm_rusd_close(c);
        return NULL;
    }

    tb_gpu_id_info_v2_t info;
    memset(&info, 0, sizeof(info));
    info.gpuId = ids.gpuIds[gpuIndex];
    st = rm_control(c->ctlConn, c->hClient, c->hClient, TB_NV0000_CTRL_CMD_GPU_GET_ID_INFO_V2, &info, sizeof(info));
    if (st != TB_NV_OK) {
        if (outRmStatus) *outRmStatus = st;
        tb_nvrm_rusd_close(c);
        return NULL;
    }

    tb_nv0080_alloc_t devParams;
    memset(&devParams, 0, sizeof(devParams));
    devParams.deviceId = info.deviceInstance;
    devParams.hClientShare = c->hClient;
    st = rm_alloc(c->ctlConn, c->hClient, c->hClient, 0xCAF00001u, TB_NV01_DEVICE_0, &devParams, sizeof(devParams), &c->hDevice);
    if (st != TB_NV_OK) {
        if (outRmStatus) *outRmStatus = st;
        tb_nvrm_rusd_close(c);
        return NULL;
    }

    tb_nv2080_alloc_t subParams;
    memset(&subParams, 0, sizeof(subParams));
    subParams.subDeviceId = info.subDeviceInstance;
    st = rm_alloc(c->ctlConn, c->hClient, c->hDevice, 0xCAF00002u, TB_NV20_SUBDEVICE_0, &subParams, sizeof(subParams), &c->hSub);
    if (st != TB_NV_OK) {
        if (outRmStatus) *outRmStatus = st;
        tb_nvrm_rusd_close(c);
        return NULL;
    }

    tb_nv00de_alloc_t rusdParams;
    rusdParams.polledDataMask = TB_RUSD_POLL_CLOCK | TB_RUSD_POLL_PERF | TB_RUSD_POLL_MEMORY |
                                TB_RUSD_POLL_POWER | TB_RUSD_POLL_THERMAL | TB_RUSD_POLL_FAN | TB_RUSD_POLL_PROC_UTIL;
    st = rm_alloc(c->ctlConn, c->hClient, c->hSub, 0xCAF00003u, TB_RM_USER_SHARED_DATA, &rusdParams, sizeof(rusdParams), &c->hRusd);
    if (st != TB_NV_OK) {
        rusdParams.polledDataMask &= ~TB_RUSD_POLL_PROC_UTIL;
        st = rm_alloc(c->ctlConn, c->hClient, c->hSub, 0xCAF00003u, TB_RM_USER_SHARED_DATA,
                      &rusdParams, sizeof(rusdParams), &c->hRusd);
    }
    if (st != TB_NV_OK) {
        if (outRmStatus) *outRmStatus = st;
        tb_nvrm_rusd_close(c);
        return NULL;
    }

    if (!open_ctl_conn(&c->mapConn, &c->mapFd)) {
        tb_nvrm_rusd_close(c);
        return NULL;
    }

    /* Probe RM620 (3184B, +32 shift) first, fall back to RM610 (3152B, +0 shift) on NV_ERR_INVALID_LIMIT */
    const size_t trySizes[2] = { TB_NVRM_RUSD_SIZE_RM620, TB_NVRM_RUSD_SIZE_RM610 };
    const uint32_t tryShifts[2] = { 32u, 0u };
    bool mapped = false;

    for (int i = 0; i < 2; i++) {
        tb_nvos33_with_fd_t mp;
        memset(&mp, 0, sizeof(mp));
        mp.hClient = c->hClient;
        mp.hDevice = c->hSub;
        mp.hMemory = c->hRusd;
        mp.offset = 0;
        mp.length = trySizes[i];
        mp.flags = TB_NVOS33_FLAGS_READ_ONLY;
        mp.fd = c->mapFd;

        if (!rm_escape(c->ctlConn, TB_NV_ESC_RM_MAP_MEMORY, &mp, sizeof(mp))) {
            st = 0xFFFFFFFFu;
            break;
        }
        st = mp.status;
        if (st == TB_NV_OK) {
            c->stubLinearAddress = mp.pLinearAddress;
            c->requestedSize = trySizes[i];
            c->layoutShiftBytes = tryShifts[i];
            mapped = true;
            break;
        }
        if (st != TB_NV_ERR_INVALID_LIMIT) {
            break;
        }
    }

    if (!mapped) {
        if (outRmStatus) *outRmStatus = st;
        tb_nvrm_rusd_close(c);
        return NULL;
    }

    mach_vm_address_t addr = 0;
    mach_vm_size_t len = 0;
    kern_return_t kr = IOConnectMapMemory64(c->mapConn, 0, mach_task_self(), &addr, &len, kIOMapAnywhere);
    if (kr != KERN_SUCCESS || addr == 0 || len < c->requestedSize) {
        if (outRmStatus) *outRmStatus = (uint32_t)kr;
        tb_nvrm_rusd_close(c);
        return NULL;
    }

    c->mappedAddr = addr;
    c->mappedSize = len;
    return c;
}

bool tb_nvrm_rusd_read(tb_nvrm_rusd_client_t *client, tb_nvrm_rusd_sample_t *outSample) {
    if (!client || !outSample || client->mappedAddr == 0 || client->mappedSize < TB_NVRM_RUSD_SIZE_RM610) {
        return false;
    }
    const uint8_t *base = (const uint8_t *)(uintptr_t)client->mappedAddr;
    size_t readable = client->requestedSize >= TB_NVRM_RUSD_SIZE_RM610 ? client->requestedSize : (size_t)client->mappedSize;
    if (readable > (size_t)client->mappedSize) {
        readable = (size_t)client->mappedSize;
    }
    return tb_nvrm_rusd_parse_buffer(base, readable, client->layoutShiftBytes, outSample);
}

void tb_nvrm_rusd_close(tb_nvrm_rusd_client_t *c) {
    if (!c) return;

    if (c->mappedAddr != 0 && c->mapConn != 0) {
        IOConnectUnmapMemory64(c->mapConn, 0, mach_task_self(), c->mappedAddr);
        c->mappedAddr = 0;
    }
    if (c->stubLinearAddress != 0 && c->ctlConn != 0 && c->hClient != 0 && c->hSub != 0 && c->hRusd != 0) {
        tb_nvos34_t u;
        memset(&u, 0, sizeof(u));
        u.hClient = c->hClient;
        u.hDevice = c->hSub;
        u.hMemory = c->hRusd;
        u.pLinearAddress = c->stubLinearAddress;
        (void)rm_escape(c->ctlConn, TB_NV_ESC_RM_UNMAP_MEMORY, &u, sizeof(u));
        c->stubLinearAddress = 0;
    }
    if (c->ctlConn != 0 && c->hClient != 0) {
        if (c->hRusd) rm_free(c->ctlConn, c->hClient, c->hSub, c->hRusd);
        if (c->hSub) rm_free(c->ctlConn, c->hClient, c->hDevice, c->hSub);
        if (c->hDevice) rm_free(c->ctlConn, c->hClient, c->hClient, c->hDevice);
        rm_free(c->ctlConn, c->hClient, 0, c->hClient);
    }
    if (c->mapConn != 0) {
        IOServiceClose(c->mapConn);
        c->mapConn = 0;
    }
    if (c->mapFd >= 0) {
        close(c->mapFd);
        c->mapFd = -1;
    }
    if (c->ctlConn != 0) {
        IOServiceClose(c->ctlConn);
        c->ctlConn = 0;
    }
    if (c->ctlFd >= 0) {
        close(c->ctlFd);
        c->ctlFd = -1;
    }
    free(c);
}

void tb_nvrm_read_tgp_status(tb_nvrm_tgp_status_t *out) {
    if (!out) return;
    memset(out, 0, sizeof(*out));
    size_t len = sizeof(out->state);
    if (sysctlbyname("debug.nvrm_tgp_state", &out->state, &len, NULL, 0) != 0) {
        return;
    }
    out->present = true;
    len = sizeof(out->enable);     (void)sysctlbyname("debug.nvrm_tgp_enable", &out->enable, &len, NULL, 0);
    len = sizeof(out->ac);         (void)sysctlbyname("debug.nvrm_tgp_ac", &out->ac, &len, NULL, 0);
    len = sizeof(out->lastStatus); (void)sysctlbyname("debug.nvrm_tgp_last_status", &out->lastStatus, &len, NULL, 0);
    len = sizeof(out->applies);    (void)sysctlbyname("debug.nvrm_tgp_applies", &out->applies, &len, NULL, 0);
}

bool tb_nvrm_read_nvaccel_vram_used(uint64_t *outInUseBytes) {
    if (!outInUseBytes) return false;
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("NVAccel"));
    if (svc == 0) return false;
    CFTypeRef prop = IORegistryEntryCreateCFProperty(svc, CFSTR("PerformanceStatistics"), kCFAllocatorDefault, 0);
    IOObjectRelease(svc);
    if (!prop) return false;

    bool found = false;
    if (CFGetTypeID(prop) == CFDictionaryGetTypeID()) {
        CFDictionaryRef dict = (CFDictionaryRef)prop;
        CFTypeRef val = CFDictionaryGetValue(dict, CFSTR("inUseVidMemoryBytes"));
        if (!val) {
            val = CFDictionaryGetValue(dict, CFSTR("vramUsedBytes"));
        }
        if (val && CFGetTypeID(val) == CFNumberGetTypeID()) {
            int64_t signedVal = 0;
            if (CFNumberGetValue((CFNumberRef)val, kCFNumberSInt64Type, &signedVal) && signedVal >= 0) {
                *outInUseBytes = (uint64_t)signedVal;
                found = true;
            }
        }
    }
    CFRelease(prop);
    return found;
}
