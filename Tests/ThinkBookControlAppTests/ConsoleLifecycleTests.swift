import AppKit
import Testing
import ThinkBookAppCore
import ThinkBookShared
@testable import ThinkBookControlApp

@MainActor
@Suite struct ConsoleLifecycleTests {
    @Test func backgroundTelemetryIsFlushedOnQuitWithoutOpeningAWindow() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try HistoryDatabase(url: directory.appendingPathComponent("history.db"))
        let recorder = HistoryRecorder(database: database)
        let store = ControlCenterStore(preferences: AppPreferences(), historyRecorder: recorder)
        var sample = store.snapshot
        let start = Int64(Date().timeIntervalSince1970) / 5 * 5
        sample.timestamp = Date(timeIntervalSince1970: Double(start))
        sample.ecCpuC = 47
        store.receiveTelemetry(sample, updatedProfiles: nil)
        sample.timestamp.addTimeInterval(5)
        sample.ecCpuC = 53
        store.receiveTelemetry(sample, updatedProfiles: nil)
        await store.stop()
        let saved = try database.query(from: start, to: start + 5)
        #expect(saved.samples.map(\.cpuC) == [47, 53])
    }

    @Test func fanControlsAcceptAsymmetricLimitsAndRejectInvertedLegacyLimits() throws {
        _ = NSApplication.shared
        let store = ControlCenterStore(preferences: AppPreferences())
        let data = Data(#"{"limits":{"min_rpm":[5500,1600],"max_rpm":[1500,5200]}}"#.utf8)
        store.snapshot = try LegacyStatusParser.parse(data: data)
        #expect(store.fanLimits == nil)
        let page = FanStudioViewController(store: store)
        _ = page.view

        let valid = FanLimits(minimum: .init(1400, 1600), maximum: .init(5500, 5200))
        store.snapshot.fanLimits = valid
        #expect(store.fanLimits == valid)
    }

    @Test func boostDraftSurvivesTelemetryRefresh() async throws {
        _ = NSApplication.shared
        let store = ControlCenterStore(preferences: AppPreferences())
        let page = CpuTuningViewController(store: store)
        let slider = try #require(findBoostSlider(in: page.view))
        slider.doubleValue = 4850
        _ = slider.sendAction(slider.action, to: slider.target)
        store.lastActionError = "refresh"
        await withCheckedContinuation { done in
            DispatchQueue.main.async { done.resume() }
        }
        #expect(slider.doubleValue == 4850)
    }

    private func findBoostSlider(in view: NSView) -> NSSlider? {
        if let slider = view as? NSSlider, slider.minValue == 4000, slider.maxValue == 5450 {
            return slider
        }
        return view.subviews.lazy.compactMap { findBoostSlider(in: $0) }.first
    }

    @Test func switchingPagesAndClosingTheWindowReleasesControllers() async throws {
        _ = NSApplication.shared
        let store = ControlCenterStore(preferences: AppPreferences())
        let pages: [(ConsoleTab, NSViewController.Type)] = [
            (.dashboard, DashboardViewController.self),
            (.performance, PerformanceViewController.self),
            (.processes, ProcessesViewController.self),
            (.fanStudio, FanStudioViewController.self),
            (.cpuTuning, CpuTuningViewController.self),
            (.diagnostics, DiagnosticsViewController.self),
            (.settings, SettingsViewController.self),
        ]
        for _ in 0..<2 {
            var closed = false
            let controller = MainWindowController(store: store) { closed = true }
            let window = try #require(controller.window)
            window.orderBack(nil)
            weak var root: NSViewController?
            root = window.contentViewController
            for (tab, pageType) in pages {
                store.selectedTab = tab
                // The store coalesces notifications onto the next main queue turn.
                await withCheckedContinuation { done in
                    DispatchQueue.main.async { done.resume() }
                }
                let page = try #require(root?.children.first)
                #expect(type(of: page) == pageType)
                #expect(root?.children.count == 1)
            }
            window.close()
            #expect(closed)
            #expect(window.contentViewController == nil)
            await withCheckedContinuation { done in
                DispatchQueue.main.async { done.resume() }
            }
            #expect(root == nil)
        }
    }

    @Test func mainConsoleSidebarIsFlippedAndDetailFillsWindowWidth() async throws {
        _ = NSApplication.shared
        let store = ControlCenterStore(preferences: AppPreferences())
        store.selectedTab = .processes
        let controller = MainWindowController(store: store) {}
        let window = try #require(controller.window)
        window.setContentSize(NSSize(width: 1160, height: 760))
        window.orderBack(nil)
        await withCheckedContinuation { done in
            DispatchQueue.main.async { done.resume() }
        }
        window.contentView?.layoutSubtreeIfNeeded()

        let rootVC = try #require(window.contentViewController as? MainConsoleViewController)
        let pageVC = try #require(rootVC.children.first as? ProcessesViewController)

        // Detail page must fill the entire width remaining after the 232pt sidebar + 1pt divider.
        #expect(pageVC.view.frame.width >= 920)
        #expect(pageVC.view.frame.height >= 700)

        // Sidebar navigation scroll view must use a flipped documentView so nav sections stay top-aligned.
        let navScrolls = findAllScrollViews(in: rootVC.view)
        let sidebarScroll = try #require(navScrolls.first { $0.frame.width > 180 && $0.frame.width < 260 })
        #expect(sidebarScroll.documentView?.isFlipped == true)

        // Performance tab must also fill the full width without gravity-area collapse.
        store.selectedTab = .performance
        await withCheckedContinuation { done in
            DispatchQueue.main.async { done.resume() }
        }
        window.contentView?.layoutSubtreeIfNeeded()
        let perfVC = try #require(rootVC.children.first as? PerformanceViewController)
        #expect(perfVC.view.frame.width >= 920)

        window.close()
    }

    @Test func bitmapChartRendersViaUpdateLayerWithoutMetalDrawOverride() throws {
        _ = NSApplication.shared
        let chart = TBChartView(frame: NSRect(x: 0, y: 0, width: 480, height: 180))
        #expect(chart.wantsUpdateLayer == true)
        let now = Date()
        chart.updateData(
            series: [
                TBChartSeries(
                    id: "cpu",
                    label: "CPU",
                    color: TBAppKitColor.cpuAccent,
                    values: [45, 52, 61],
                    timestamps: [now.addingTimeInterval(-20), now.addingTimeInterval(-10), now]
                )
            ],
            rules: [],
            xDomain: now.addingTimeInterval(-30)...now,
            yDomain: TBChartYDomain.temperature(values: [45, 52, 61]),
            yTickFormatter: { "\(Int($0))°" }
        )
        chart.updateLayer()
        #expect(chart.chartRedrawCount >= 1)
        #expect(chart.layer?.contents != nil)
    }

    private func findAllScrollViews(in view: NSView) -> [NSScrollView] {
        var result: [NSScrollView] = []
        if let sv = view as? NSScrollView {
            result.append(sv)
        }
        for sub in view.subviews {
            result.append(contentsOf: findAllScrollViews(in: sub))
        }
        return result
    }
}
