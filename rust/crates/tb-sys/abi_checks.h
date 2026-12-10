#include <stddef.h>
#include "../../../Sources/CThinkBookABI/include/thinkbook_fan_abi.h"
#include "../../../Sources/CThinkBookABI/include/thinkbook_smu_abi.h"
#include "thinkbook_nvrm_rusd.h"

_Static_assert(_Alignof(ThinkBookSnapshotV2) == 8 && offsetof(ThinkBookSnapshotV2, values) == 48, "fan snapshot");
_Static_assert(_Alignof(ThinkBookLimitsV2) == 4 && offsetof(ThinkBookLimitsV2, wqa9Flags) == 36, "fan limits");
_Static_assert(_Alignof(ThinkBookSetTargetsV2) == 4 && offsetof(ThinkBookSetTargetsV2, leaseMs) == 8, "fan request");
_Static_assert(sizeof(tb_nvrm_rusd_sample_t) == 208 && _Alignof(tb_nvrm_rusd_sample_t) == 8, "RUSD sample");
_Static_assert(offsetof(tb_nvrm_rusd_sample_t, gpuTempC) == 96 && offsetof(tb_nvrm_rusd_sample_t, fanRPM) == 200, "RUSD fields");
_Static_assert(sizeof(tb_nvrm_gpu_proc_entry_t) == 20 && _Alignof(tb_nvrm_gpu_proc_entry_t) == 4, "RUSD process");
_Static_assert(sizeof(tb_nvrm_gpu_proc_snapshot_t) == 656 && _Alignof(tb_nvrm_gpu_proc_snapshot_t) == 8, "RUSD processes");
_Static_assert(offsetof(tb_nvrm_gpu_proc_snapshot_t, entries) == 12, "RUSD process entries");
_Static_assert(sizeof(tb_nvrm_tgp_status_t) == 24 && _Alignof(tb_nvrm_tgp_status_t) == 4, "TGP");
_Static_assert(offsetof(tb_nvrm_tgp_status_t, applies) == 20, "TGP fields");
