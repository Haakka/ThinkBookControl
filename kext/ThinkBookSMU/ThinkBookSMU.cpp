#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#include <IOKit/IOLib.h>
#include <IOKit/IOService.h>
#include <IOKit/IOUserClient.h>
#include <IOKit/pci/IOPCIDevice.h>
#include <i386/proc_reg.h>
#include <kern/clock.h>
#include <pexpert/pexpert.h>
#include <sys/proc.h>
#include <string.h>

#include "nmsmn_policy.h"
#include "thinkbook_smu_abi.h"

#define TBSMU_INDEX 0xB8
#define TBSMU_DATA  0xBC

static constexpr uint32_t kRaplPowerUnit = 0xC0010299;
static constexpr uint32_t kRaplPackageEnergy = 0xC001029B;

static void cpuid(uint32_t leaf, uint32_t &a, uint32_t &b, uint32_t &c, uint32_t &d) {
    __asm__ volatile("cpuid" : "=a"(a), "=b"(b), "=c"(c), "=d"(d) : "a"(leaf), "c"(0));
}

static bool isZenCpu() {
    uint32_t a, b, c, d;
    cpuid(0, a, b, c, d);
    if (a < 1 || b != 0x68747541u || d != 0x69746E65u || c != 0x444D4163u) return false;
    cpuid(1, a, b, c, d);
    uint32_t fam = (a >> 8) & 0xF;
    if (fam == 0xF) fam += (a >> 20) & 0xFF;
    return fam == 0x17 || fam == 0x19 || fam == 0x1A;
}

static bool supportsRapl() {
    if (!isZenCpu()) return false;
    uint32_t a, b, c, d;
    cpuid(1, a, b, c, d);
    if (!(d & (1u << 5)) || (c & (1u << 31))) return false; // MSR support, bare metal
    cpuid(0x80000000, a, b, c, d);
    if (a < 0x80000007) return false;
    cpuid(0x80000007, a, b, c, d);
    return (d & (1u << 14)) != 0;
}

class LocalThinkBookSMU : public IOService {
    OSDeclareDefaultStructors(LocalThinkBookSMU)
    friend class LocalThinkBookSMUClient;
    IOPCIDevice *bridge {nullptr};
    IOLock *lock {nullptr};
    bool quiescing {false};
    void detachBridge();
    IOReturn smnAccess(uint32_t addr, uint32_t *value, bool write);
    IOReturn readRapl(uint64_t *output);

public:
    bool init(OSDictionary *properties = nullptr) override;
    bool start(IOService *provider) override;
    bool willTerminate(IOService *provider, IOOptionBits options) override;
    void stop(IOService *provider) override;
    void free() override;
};

class LocalThinkBookSMUClient : public IOUserClient {
    OSDeclareDefaultStructors(LocalThinkBookSMUClient)
    // Published by start and retained through free. The owner's lock protects ready.
    LocalThinkBookSMU *owner {nullptr};
    bool ready {false};
    bool raplOnly {false};
    void quiesce();
    IOReturn dispatchLocked(uint32_t selector, IOExternalMethodArguments *args);

public:
    bool initWithTask(task_t owningTask, void *securityToken, UInt32 type, OSDictionary *properties) override;
    bool start(IOService *provider) override;
    IOReturn clientClose() override;
    bool willTerminate(IOService *provider, IOOptionBits options) override;
    void stop(IOService *provider) override;
    void free() override;
    IOReturn externalMethod(uint32_t selector, IOExternalMethodArguments *args,
                            IOExternalMethodDispatch *dispatch, OSObject *target, void *reference) override;
};

OSDefineMetaClassAndStructors(LocalThinkBookSMU, IOService)
OSDefineMetaClassAndStructors(LocalThinkBookSMUClient, IOUserClient)

bool LocalThinkBookSMU::init(OSDictionary *properties) {
    if (!IOService::init(properties)) return false;
    lock = IOLockAlloc();
    return lock != nullptr;
}

bool LocalThinkBookSMU::start(IOService *provider) {
    int on = 0;
    if (!PE_parse_boot_argn("nmsmn", &on, sizeof on) || on != 1) return false;
    auto *pci = OSDynamicCast(IOPCIDevice, provider);
    if (!pci || pci->getBusNumber() != 0 || pci->getDeviceNumber() != 0 || pci->getFunctionNumber() != 0) {
        return false;
    }
    if (pci->configRead16(0) != 0x1022 || !isZenCpu()) return false;
    if (!IOService::start(provider)) return false;

    IOLockLock(lock);
    const bool ready = !quiescing && !isInactive() && !pci->isInactive();
    if (ready) {
        bridge = pci;
        bridge->retain();
    }
    IOLockUnlock(lock);
    if (!ready) {
        IOService::stop(provider);
        return false;
    }
    IOLog("ThinkBookSMU v1.1.0: SMU mailbox active on host bridge 1022:%04x\n", pci->configRead16(2));
    registerService();
    return true;
}

void LocalThinkBookSMU::detachBridge() {
    if (!lock) return;
    IOLockLock(lock);
    auto *pci = bridge;
    bridge = nullptr;
    quiescing = true;
    IOLockUnlock(lock);
    OSSafeReleaseNULL(pci);
}

bool LocalThinkBookSMU::willTerminate(IOService *provider, IOOptionBits options) {
    detachBridge();
    return IOService::willTerminate(provider, options);
}

void LocalThinkBookSMU::stop(IOService *provider) {
    detachBridge();
    IOService::stop(provider);
}

void LocalThinkBookSMU::free() {
    detachBridge();
    if (lock) {
        IOLockFree(lock);
        lock = nullptr;
    }
    IOService::free();
}

IOReturn LocalThinkBookSMU::smnAccess(uint32_t addr, uint32_t *value, bool write) {
    if (write ? nmsmn_check_write(addr, *value) != 0 : !nmsmn_allowed(addr)) {
        return kIOReturnNotPermitted;
    }
    bridge->configWrite32(TBSMU_INDEX, addr);
    if (write) bridge->configWrite32(TBSMU_DATA, *value);
    else *value = bridge->configRead32(TBSMU_DATA);
    return kIOReturnSuccess;
}

IOReturn LocalThinkBookSMU::readRapl(uint64_t *output) {
    if (!supportsRapl()) return kIOReturnUnsupported;
    output[0] = rdmsr64(kRaplPowerUnit);
    output[1] = rdmsr64(kRaplPackageEnergy);
    uint64_t uptime;
    clock_get_uptime(&uptime);
    absolutetime_to_nanoseconds(uptime, &output[2]);
    return kIOReturnSuccess;
}

bool LocalThinkBookSMUClient::initWithTask(task_t owningTask, void *securityToken, UInt32 type, OSDictionary *properties) {
    if (!IOUserClient::initWithTask(owningTask, securityToken, type, properties)) return false;
    if (type != kTBSMUConnSmu && type != kTBSMUConnRapl) return false;
    if (clientHasPrivilege(owningTask, kIOClientPrivilegeAdministrator) != kIOReturnSuccess) return false;
    raplOnly = (type == kTBSMUConnRapl);
    if (!raplOnly) {
        char name[MAXCOMLEN + 1] = {};
        proc_selfname(name, sizeof name);
        return strncmp(name, "ryzenadj", sizeof name) == 0;
    }
    // proc_selfname uses the long BSD process name. The daemon name exceeds MAXCOMLEN.
    char name[2 * MAXCOMLEN + 1] = {};
    proc_selfname(name, sizeof name);
    return strcmp(name, "thinkbook-controld") == 0 || strcmp(name, "thinkbook-cli") == 0
        || strcmp(name, "ryzenadj") == 0;
}

bool LocalThinkBookSMUClient::start(IOService *provider) {
    auto *drv = OSDynamicCast(LocalThinkBookSMU, provider);
    if (!drv || !drv->lock || !IOUserClient::start(provider)) return false;
    owner = drv;
    owner->retain();
    IOLockLock(owner->lock);
    ready = owner->bridge && !owner->isInactive() && !isInactive();
    const bool started = ready;
    IOLockUnlock(owner->lock);
    if (!started) IOUserClient::stop(provider);
    return started;
}

IOReturn LocalThinkBookSMUClient::clientClose() {
    quiesce();
    if (!isInactive()) terminate();
    return kIOReturnSuccess;
}

void LocalThinkBookSMUClient::quiesce() {
    if (!owner) return;
    IOLockLock(owner->lock);
    ready = false;
    IOLockUnlock(owner->lock);
}

bool LocalThinkBookSMUClient::willTerminate(IOService *provider, IOOptionBits options) {
    quiesce();
    return IOUserClient::willTerminate(provider, options);
}

void LocalThinkBookSMUClient::stop(IOService *provider) {
    quiesce();
    IOUserClient::stop(provider);
}

void LocalThinkBookSMUClient::free() {
    OSSafeReleaseNULL(owner);
    IOUserClient::free();
}

IOReturn LocalThinkBookSMUClient::externalMethod(uint32_t selector, IOExternalMethodArguments *args,
                                                 IOExternalMethodDispatch *, OSObject *, void *) {
    if (!owner || !args || isInactive()) return kIOReturnNotReady;
    if (clientHasPrivilege(current_task(), kIOClientPrivilegeAdministrator) != kIOReturnSuccess) {
        return kIOReturnNotPrivileged;
    }
    if (selector >= kTBSMUCount) return kIOReturnBadArgument;
    if (raplOnly != (selector == kTBSMUReadRapl)) return kIOReturnNotPermitted;

    // Termination marks services inactive under arbitration. Hold both services
    // during RAPL so neither can go inactive between the state check and RDMSR.
    if (raplOnly && !owner->lockForArbitration(false)) return kIOReturnNotReady;
    if (raplOnly && !lockForArbitration(false)) {
        owner->unlockForArbitration();
        return kIOReturnNotReady;
    }
    IOLockLock(owner->lock);
    IOReturn result = ready && owner->bridge && !isInactive() && !owner->isInactive()
        ? dispatchLocked(selector, args) : kIOReturnNotReady;
    IOLockUnlock(owner->lock);
    if (raplOnly) {
        unlockForArbitration();
        owner->unlockForArbitration();
    }
    return result;
}

IOReturn LocalThinkBookSMUClient::dispatchLocked(uint32_t selector, IOExternalMethodArguments *args) {
    if (selector == kTBSMUReadRapl && args->scalarInputCount == 0
        && args->scalarOutputCount == kTBSMURaplOutputCount && args->scalarOutput) {
        return owner->readRapl(args->scalarOutput);
    }
    if (selector == kTBSMURead && args->scalarInputCount == 1 && args->scalarOutputCount == 1
        && args->scalarInput && args->scalarOutput) {
        uint32_t v = 0;
        IOReturn r = owner->smnAccess(static_cast<uint32_t>(args->scalarInput[0]), &v, false);
        if (r == kIOReturnSuccess) args->scalarOutput[0] = v;
        return r;
    }
    if (selector == kTBSMUWrite && args->scalarInputCount == 2 && args->scalarOutputCount == 0
        && args->scalarInput) {
        uint32_t v = static_cast<uint32_t>(args->scalarInput[1]);
        return owner->smnAccess(static_cast<uint32_t>(args->scalarInput[0]), &v, true);
    }
    return kIOReturnBadArgument;
}
