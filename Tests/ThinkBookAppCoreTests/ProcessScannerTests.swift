import Darwin
import Testing
import ThinkBookAppCore
import ThinkBookShared

@Suite struct ProcessScannerTests {
    @Test func mergesEveryGpuEngineByPIDAndPreservesProcessData() {
        let first = ProcessEntry(pid: 10, ppid: 1, name: "Render", cpuPct: 130, memoryBytes: 1_024)
        let second = ProcessEntry(pid: 20, name: "Encode", gpuUtilPct: 4)
        let entries = ProcessScanner.mergeGpuUsage(into: [first, second], gpuProcesses: [
            GpuProcessUsage(pid: 30, gpuUtilPct: 99, memUtilPct: 99, encUtilPct: 99, decUtilPct: 99),
            GpuProcessUsage(pid: 10, gpuUtilPct: 65, memUtilPct: 30, encUtilPct: 10, decUtilPct: 9),
            GpuProcessUsage(pid: 10, gpuUtilPct: 50, memUtilPct: 40, encUtilPct: 6, decUtilPct: 80),
        ])

        var expected = first
        expected.gpuUtilPct = 65
        expected.gpuMemUtilPct = 40
        expected.gpuEncUtilPct = 10
        expected.gpuDecUtilPct = 80
        #expect(entries == [expected, second])
        #expect(entries.first?.maxGpuUtilPct == 80)
        #expect(ProcessScanner.mergeGpuUsage(into: [first, second], gpuProcesses: []) == [first, second])
    }

    @Test func buildsHierarchyInInputOrderAndPromotesOrphans() {
        let entries = [
            ProcessEntry(pid: 13, ppid: 12), ProcessEntry(pid: 11, ppid: 10), ProcessEntry(pid: 12, ppid: 10),
            ProcessEntry(pid: 10), ProcessEntry(pid: 21, ppid: 20), ProcessEntry(pid: 20, ppid: 99),
        ]
        let tree = ProcessScanner.buildTree(from: entries)
        #expect(tree.map(\.id) == [10, 11, 12, 13, 20, 21])
        #expect(tree.map(\.depth) == [0, 1, 1, 2, 0, 1])
        #expect(tree.map(\.hasChildren) == [true, false, true, false, true, false])
        #expect(tree.map(\.entry) == [entries[3], entries[1], entries[2], entries[0], entries[5], entries[4]])
    }

    @Test func collapsedSubtreesKeepOnlyTheCollapsedRows() {
        let entries = [
            ProcessEntry(pid: 10), ProcessEntry(pid: 11, ppid: 10), ProcessEntry(pid: 12, ppid: 11),
            ProcessEntry(pid: 20, ppid: 99), ProcessEntry(pid: 21, ppid: 20),
        ]
        let collapsed = ProcessScanner.buildTree(from: entries, collapsedPIDs: [11, 20, 99])
        #expect(collapsed.map(\.id) == [10, 11, 20])
        #expect(collapsed.map(\.depth) == [0, 1, 0])
        #expect(collapsed.allSatisfy { $0.hasChildren })
        #expect(ProcessScanner.buildTree(from: entries, collapsedPIDs: [10]).map(\.id) == [10, 20, 21])
    }

    @Test func breaksCyclesAndKeepsDescendantsHiddenWhenCycleRootIsCollapsed() {
        let entries = [
            ProcessEntry(pid: 12, ppid: 11), ProcessEntry(pid: 10, ppid: 11), ProcessEntry(pid: 11, ppid: 10),
            ProcessEntry(pid: 20, ppid: 20), ProcessEntry(pid: 12),
        ]
        let tree = ProcessScanner.buildTree(from: entries)
        #expect(tree.map(\.id) == [11, 12, 10, 20])
        #expect(tree.map(\.depth) == [0, 1, 1, 0])
        #expect(tree.map(\.hasChildren) == [true, false, false, false])
        #expect(ProcessScanner.buildTree(from: entries, collapsedPIDs: [11]).map(\.id) == [11, 20])
    }

    @Test(arguments: [Int32.min, -1, 0, 1, getpid()])
    func rejectsProtectedPIDs(_ pid: Int32) {
        #expect(throws: ProcessTerminationError.protectedProcess) {
            try ProcessScanner.terminate(pid: pid, force: false)
        }
        #expect(throws: ProcessTerminationError.protectedProcess) {
            try ProcessScanner.terminate(pid: pid, force: true, ownerUID: getuid())
        }
    }

    @Test func rejectsNonOwnedUIDAndChecksLiveOwnerForMatchingHook() {
        let otherUID: UInt32 = getuid() == 0 ? 501 : 0
        let missingPID = Int32.max
        #expect(throws: ProcessTerminationError.notOwnedByCurrentUser) {
            try ProcessScanner.terminate(pid: missingPID, force: true, ownerUID: otherUID)
        }
        #expect(throws: ProcessTerminationError.failed(ESRCH)) {
            try ProcessScanner.terminate(pid: missingPID, force: false, ownerUID: getuid())
        }
    }

    @Test func liveScanFindsCurrentProcessAndResetDiscardsRates() throws {
        let scanner = ProcessScanner()
        let pid = getpid()
        let gpuProcesses = [GpuProcessUsage(pid: pid, gpuUtilPct: 10, memUtilPct: 20, encUtilPct: 30, decUtilPct: 40)]
        let initial = try #require(scanner.scan(gpuProcesses: gpuProcesses).first { $0.pid == pid })
        #expect(initial.ppid == getppid())
        #expect(initial.uid == getuid())
        #expect(initial.isCurrentUserOwned)
        #expect(initial.startTime != nil)
        #expect(!initial.name.isEmpty)
        #expect(!initial.userName.isEmpty)
        #expect(!initial.executablePath.isEmpty)
        #expect(initial.memoryBytes > 0)
        #expect(initial.maxGpuUtilPct == 40)
        #expect(initial.cpuPct == 0)
        #expect(initial.diskReadBytesPerSec == 0)
        #expect(initial.diskWriteBytesPerSec == 0)

        let next = try #require(scanner.scan().first { $0.pid == pid })
        #expect(next.cpuPct.isFinite && next.cpuPct > 0)
        #expect(next.diskReadBytesPerSec.isFinite && next.diskReadBytesPerSec >= 0)
        #expect(next.diskWriteBytesPerSec.isFinite && next.diskWriteBytesPerSec >= 0)
        #expect(next.maxGpuUtilPct == 0)

        scanner.reset()
        let reset = try #require(scanner.scan().first { $0.pid == pid })
        #expect(reset.cpuPct == 0)
        #expect(reset.diskReadBytesPerSec == 0)
        #expect(reset.diskWriteBytesPerSec == 0)
    }

    @Test func topSnapshotHonorsLimitAndRanksByUtilizationThenMemory() {
        #expect(ProcessScanner.captureTopSnapshot(limit: 0).isEmpty)
        #expect(ProcessScanner.captureTopSnapshot(limit: -1).isEmpty)
        let top = ProcessScanner.captureTopSnapshot(limit: 5)
        #expect(top.count == 5)
        #expect(Set(top.map(\.pid)).count == top.count)
        for (lhs, rhs) in zip(top, top.dropFirst()) {
            let lhsUtilization = max(lhs.cpuPct, Double(lhs.maxGpuUtilPct))
            let rhsUtilization = max(rhs.cpuPct, Double(rhs.maxGpuUtilPct))
            #expect(lhsUtilization >= rhsUtilization)
            if lhsUtilization == rhsUtilization { #expect(lhs.memoryBytes >= rhs.memoryBytes) }
        }
    }
}
