// SPDX-License-Identifier: GPL-2.0
// Firmware queries and verified tuning for the ThinkBook 16p Gen 6's 9955HX.
#include <errno.h>
#include <inttypes.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <unistd.h>

#include "ryzenadj.h"
#include "ryzenadj_priv.h"

enum {
    // ZenStates-Core Zen4/Zen5Settings and the ZenMaster Fire Range table
    get_core_curve_offset = 0xD5,
    get_boost_limit = 0x6E,
    set_boost_limit = 0x70,
    min_firmware_boost = 3000,
    max_firmware_boost = 5450,
    unsupported_operation = 6,
    cores_per_ccd = 8,
    core_count = 16,
};

int ryzenadj_main(int argc, const char **argv);
void thinkbook_smn_clear_error(void);
bool thinkbook_smn_had_error(void);

static bool is_target_cpu(void) {
    char brand[128] = {0};
    size_t brand_length = sizeof brand;
    int cores = 0;
    size_t core_length = sizeof cores;
    return sysctlbyname("machdep.cpu.brand_string", brand, &brand_length, NULL, 0) == 0
        && memchr(brand, '\0', sizeof brand) != NULL
        && strstr(brand, "AMD Ryzen 9 9955HX 16-Core Processor") != NULL
        && sysctlbyname("hw.physicalcpu", &cores, &core_length, NULL, 0) == 0
        && core_length == sizeof cores && cores == 16;
}

static bool may_use_mailbox(void) {
    struct stat info;
    return lstat("/tmp/skip-cpu-tune", &info) == -1 && errno == ENOENT;
}

static bool send_request(ryzen_access ry, uint32_t message, uint32_t arg,
                         uint32_t *status, uint32_t *value) {
    if (!may_use_mailbox()) return false;
    smu_service_args_t arguments = {.arg0 = arg};
    thinkbook_smn_clear_error();
    *status = smu_service_req(ry->psmu, message, &arguments);
    if (value != NULL) *value = arguments.arg0;
    return !thinkbook_smn_had_error();
}

static uint32_t core_selector(unsigned slot) {
    return ((slot / cores_per_ccd) << 28) | ((slot % cores_per_ccd) << 20);
}

static ryzen_access open_supported_cpu(void) {
    if (geteuid() != 0 || !may_use_mailbox() || !is_target_cpu()) {
        fputs("ThinkBook CPU tuning requires root, active SMU access, and a 16-core Ryzen 9 9955HX.\n", stderr);
        return NULL;
    }
    ryzen_access ry = init_ryzenadj();
    if (ry != NULL && get_cpu_family(ry) != FAM_FIRERANGE) {
        cleanup_ryzenadj(ry);
        fputs("RyzenAdj did not identify Fire Range.\n", stderr);
        return NULL;
    }
    return ry;
}

static int diagnostics(void) {
    ryzen_access ry = open_supported_cpu();
    if (ry == NULL) return 1;

    uint32_t core_status[core_count], core_raw[core_count];
    uint32_t boost_status, boost_raw;
    for (unsigned slot = 0; slot < core_count; ++slot) {
        if (!send_request(ry, get_core_curve_offset, core_selector(slot), &core_status[slot], &core_raw[slot])) goto inhibited;
    }
    if (!send_request(ry, get_boost_limit, 0, &boost_status, &boost_raw)) goto inhibited;
    cleanup_ryzenadj(ry);

    fputs("{\"cores\":[", stdout);
    for (unsigned slot = 0; slot < core_count; ++slot) {
        printf("%s{\"ccd\":%u,\"core\":%u,\"status\":%" PRIu32 ",\"raw\":%" PRIu32 "}",
               slot == 0 ? "" : ",", slot / cores_per_ccd, slot % cores_per_ccd, core_status[slot], core_raw[slot]);
    }
    printf("],\"boost\":{\"status\":%" PRIu32 ",\"raw\":%" PRIu32 "}}\n", boost_status, boost_raw);
    return 0;

inhibited:
    cleanup_ryzenadj(ry);
    fputs("CPU tuning was paused during the SMU query.\n", stderr);
    return 1;
}

static int read_core_offset(ryzen_access ry, unsigned slot, int *offset) {
    uint32_t status, raw;
    if (!send_request(ry, get_core_curve_offset, core_selector(slot), &status, &raw)) return ADJ_ERR_MEMORY_ACCESS;
    if (status == REP_MSG_UnknownCmd) return ADJ_ERR_SMU_UNSUPPORTED;
    if (status != REP_MSG_OK) return ADJ_ERR_SMU_REJECTED;
    int32_t value = (int32_t)raw;
    if (value < -50 || value > 50) return ADJ_ERR_SMU_REJECTED;
    *offset = value;
    return 0;
}

static int write_core_offset(ryzen_access ry, unsigned slot, int offset) {
    // The AMD selector uses separate CCD and core fields above a signed 16-bit margin.
    if (!may_use_mailbox()) return ADJ_ERR_SMU_REJECTED;
    thinkbook_smn_clear_error();
    int result = set_coper(ry, core_selector(slot) | (uint16_t)offset);
    return thinkbook_smn_had_error() ? ADJ_ERR_MEMORY_ACCESS : result;
}

static bool verify_offsets(ryzen_access ry, const int expected[core_count]) {
    for (unsigned slot = 0; slot < core_count; ++slot) {
        int observed;
        if (read_core_offset(ry, slot, &observed) != 0 || observed != expected[slot]) return false;
    }
    return true;
}

static int set_offsets(int first, int second, bool all_core) {
    ryzen_access ry = open_supported_cpu();
    if (ry == NULL) return 3;

    int previous[core_count], expected[core_count];
    for (unsigned slot = 0; slot < core_count; ++slot) {
        int result = read_core_offset(ry, slot, &previous[slot]);
        if (result != 0) {
            fprintf(stderr, "Unable to read original offset for CCD%u core %u.\n", slot / cores_per_ccd, slot % cores_per_ccd);
            cleanup_ryzenadj(ry);
            return result == ADJ_ERR_SMU_UNSUPPORTED ? unsupported_operation : 3;
        }
        expected[slot] = slot < cores_per_ccd ? first : second;
    }

    int result = 0;
    bool changed = false;
    if (all_core) {
        thinkbook_smn_clear_error();
        if (!may_use_mailbox() || set_coall(ry, (uint32_t)first & 0xFFFFF) != 0 || thinkbook_smn_had_error()) {
            result = ADJ_ERR_SMU_REJECTED;
        }
    } else {
        for (unsigned slot = 0; slot < core_count && result == 0; ++slot) {
            if (expected[slot] != previous[slot]) {
                result = write_core_offset(ry, slot, expected[slot]);
                changed = true;
            }
        }
    }
    if (result == 0 && verify_offsets(ry, expected)) {
        cleanup_ryzenadj(ry);
        if (!all_core && changed) puts("Verified per-CCD write");
        puts("Verified Curve Optimizer offsets");
        return 0;
    }

    // A partial write or aliased selector can affect any slot. Restore and verify the entire snapshot.
    for (unsigned slot = 0; slot < core_count && may_use_mailbox(); ++slot) {
        int observed;
        if (read_core_offset(ry, slot, &observed) != 0 || observed != previous[slot]) {
            (void)write_core_offset(ry, slot, previous[slot]);
        }
    }
    bool restored = verify_offsets(ry, previous);
    cleanup_ryzenadj(ry);
    fflush(stdout);
    fputs(restored ? "Curve Optimizer verification failed. Original offsets restored.\n"
                   : "Curve Optimizer verification failed. Original offsets could not be verified.\n", stderr);
    if (!restored) return 5;
    return result == ADJ_ERR_SMU_UNSUPPORTED ? unsupported_operation : 4;
}

static bool read_boost(ryzen_access ry, uint32_t *mhz, uint32_t *status) {
    if (!send_request(ry, get_boost_limit, 0, status, mhz)) {
        *status = 0;
        return false;
    }
    return *status == REP_MSG_OK
        && *mhz >= min_firmware_boost && *mhz <= max_firmware_boost;
}

static int boost_limit(uint32_t requested) {
    ryzen_access ry = open_supported_cpu();
    if (ry == NULL) return 3;

    uint32_t original, confirmed, read_status;
    if (!read_boost(ry, &original, &read_status)) {
        cleanup_ryzenadj(ry);
        fputs("Unable to read the current boost limit.\n", stderr);
        return read_status == REP_MSG_UnknownCmd ? unsupported_operation : 3;
    }
    if (requested == 0 || requested == original) {
        cleanup_ryzenadj(ry);
        printf("Verified Fmax %" PRIu32 " MHz\n", original);
        return 0;
    }

    uint32_t status = 0;
    bool sent = send_request(ry, set_boost_limit, requested, &status, NULL);
    bool accepted = sent && status == REP_MSG_OK;
    bool readable = read_boost(ry, &confirmed, &read_status);
    if (accepted && readable && confirmed == requested) {
        cleanup_ryzenadj(ry);
        puts("Verified Fmax write");
        printf("Verified Fmax %" PRIu32 " MHz\n", confirmed);
        return 0;
    }

    uint32_t observed = readable ? confirmed : 0;
    bool restored = readable && confirmed == original;
    if (!restored) {
        uint32_t restore_status;
        (void)send_request(ry, set_boost_limit, original, &restore_status, NULL);
        restored = read_boost(ry, &confirmed, &read_status) && confirmed == original;
    }
    cleanup_ryzenadj(ry);
    fflush(stdout);
    fprintf(stderr, "Fmax verification failed for %" PRIu32 " MHz (SMU status 0x%02" PRIx32 "). ", requested, status);
    if (readable) fprintf(stderr, "Read back %" PRIu32 " MHz. ", observed);
    fputs(restored ? "Original limit restored.\n" : "Original limit could not be verified.\n", stderr);
    if (!restored) return 5;
    return sent && status == REP_MSG_UnknownCmd ? unsupported_operation : 4;
}

static bool parse_number(const char *value, char **end, int min, int max, int *result) {
    errno = 0;
    long parsed = strtol(value, end, 10);
    if (*end == value || errno != 0 || parsed < min || parsed > max) return false;
    *result = (int)parsed;
    return true;
}

int main(int argc, const char **argv) {
    if (argc >= 2 && strcmp(argv[1], "--thinkbook-cpu-tuning-status") == 0) {
        if (argc == 2) return diagnostics();
        fputs("--thinkbook-cpu-tuning-status must be used on its own.\n", stderr);
        return 2;
    }
    if (argc >= 2) {
        const char boost_option[] = "--thinkbook-set-fmax=";
        if (strcmp(argv[1], "--thinkbook-read-fmax") == 0 && argc == 2) return boost_limit(0);
        if (strncmp(argv[1], boost_option, sizeof boost_option - 1) == 0) {
            char *end;
            int mhz;
            if (argc == 2 && parse_number(argv[1] + sizeof boost_option - 1, &end,
                                          min_firmware_boost, max_firmware_boost, &mhz) && *end == '\0') {
                return boost_limit((uint32_t)mhz);
            }
            fputs("Use one ThinkBook Fmax option with a whole number of MHz.\n", stderr);
            return 2;
        }
        const char ccd_option[] = "--thinkbook-set-ccd-co=";
        const char all_option[] = "--thinkbook-set-verified-all-co=";
        bool all_core = strncmp(argv[1], all_option, sizeof all_option - 1) == 0;
        if (all_core || strncmp(argv[1], ccd_option, sizeof ccd_option - 1) == 0) {
            const char *value = argv[1] + (all_core ? sizeof all_option - 1 : sizeof ccd_option - 1);
            char *end;
            int first, second;
            if (argc == 2 && parse_number(value, &end, -25, 0, &first)) {
                if (all_core && *end == '\0') return set_offsets(first, first, true);
                if (!all_core && *end == ',' && parse_number(end + 1, &end, -25, 0, &second) && *end == '\0') {
                    return set_offsets(first, second, false);
                }
            }
            fputs("Use one ThinkBook Curve Optimizer option with offsets in -25...0.\n", stderr);
            return 2;
        }
    }
    int status = ryzenadj_main(argc, argv);
    return status == 0 && thinkbook_smn_had_error() ? 1 : status;
}
