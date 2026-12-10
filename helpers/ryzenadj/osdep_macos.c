// SPDX-License-Identifier: MIT
#include <IOKit/IOKitLib.h>
#include <inttypes.h>
#include <stdlib.h>

#include "nb_smu_ops.h"
#include "thinkbook_smu_abi.h"

static bool mailbox_io_failed;

void thinkbook_smn_clear_error(void) { mailbox_io_failed = false; }
bool thinkbook_smn_had_error(void) { return mailbox_io_failed; }

os_access_obj_t *init_os_access_obj(void) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("LocalThinkBookSMU"));
    if (service == IO_OBJECT_NULL) {
        fputs("LocalThinkBookSMU is unavailable.\n", stderr);
        return NULL;
    }

    io_connect_t connection = IO_OBJECT_NULL;
    kern_return_t status = IOServiceOpen(service, mach_task_self(), kTBSMUConnSmu, &connection);
    IOObjectRelease(service);
    if (status != KERN_SUCCESS) {
        fprintf(stderr, "Unable to open LocalThinkBookSMU (0x%x).\n", status);
        return NULL;
    }

    os_access_obj_t *access = calloc(1, sizeof *access);
    if (access == NULL) {
        IOServiceClose(connection);
        return NULL;
    }
    access->access.kmod.smn_fd = (int)connection;
    thinkbook_smn_clear_error();
    return access;
}

void free_os_access_obj(os_access_obj_t *access) {
    if (access == NULL) return;
    IOServiceClose((io_connect_t)access->access.kmod.smn_fd);
    free(access);
}

uint32_t smn_reg_read(const os_access_obj_t *access, uint32_t address) {
    uint64_t input = address, value;
    uint32_t count = 1;
    kern_return_t status = IOConnectCallScalarMethod((io_connect_t)access->access.kmod.smn_fd,
                                                     kTBSMURead, &input, 1, &value, &count);
    if (status == KERN_SUCCESS && count == 1 && value <= UINT32_MAX) return (uint32_t)value;
    mailbox_io_failed = true;
    fprintf(stderr, "SMU mailbox read failed at 0x%" PRIx32 " (0x%x).\n", address, status);
    return UINT32_MAX;
}

void smn_reg_write(const os_access_obj_t *access, uint32_t address, uint32_t value) {
    uint64_t input[] = {address, value};
    kern_return_t status = IOConnectCallScalarMethod((io_connect_t)access->access.kmod.smn_fd,
                                                     kTBSMUWrite, input, 2, NULL, NULL);
    if (status != KERN_SUCCESS) {
        mailbox_io_failed = true;
        fprintf(stderr, "SMU mailbox write failed at 0x%" PRIx32 " (0x%x).\n", address, status);
    }
}

int init_mem_obj(os_access_obj_t *access, uintptr_t address) {
    (void)access;
    (void)address;
    return -1;
}

int copy_pm_table(const os_access_obj_t *access, void *buffer, size_t size) {
    (void)access;
    (void)buffer;
    (void)size;
    return -1;
}

int compare_pm_table(const void *buffer, size_t size) {
    (void)buffer;
    (void)size;
    return -1;
}

bool is_using_smu_driver(void) { return false; }
