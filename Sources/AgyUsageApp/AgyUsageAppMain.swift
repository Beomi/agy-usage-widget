#if canImport(AgyUsageCore)
import AgyUsageCore
#endif
import AppKit
import Combine
import WidgetKit

@main
enum AgyUsageAppMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let monitor = UsageMonitor()
    private let updater = AutoUpdateController()
    private var statusBarController: StatusBarController?
    private var floatingWidgetController: FloatingWidgetController?
    private var settingsCancellable: AnyCancellable?
    private var snapshotCancellable: AnyCancellable?
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var lastWidgetReloadAt: Date = .distantPast

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusBarController = StatusBarController(
            monitor: monitor,
            updater: updater,
            onToggleFloatingWidget: { [weak self] in
                self?.toggleFloatingWidget()
            },
            onQuit: {
                NSApplication.shared.terminate(nil)
            }
        )

        floatingWidgetController = FloatingWidgetController(monitor: monitor)
        floatingWidgetController?.setVisible(monitor.settings.showFloatingWidget)

        snapshotCancellable = monitor.$snapshot
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snapshot in
                guard let self else { return }
                self.statusBarController?.update(
                    snapshot: snapshot,
                    showPercentage: self.monitor.settings.showPercentageInMenuBar
                )
                if let snapshot, self.shouldReloadWidgetKit(for: snapshot) {
                    self.lastWidgetReloadAt = Date()
                    WidgetCenter.shared.reloadAllTimelines()
                }
            }

        settingsCancellable = monitor.$settings
            .receive(on: DispatchQueue.main)
            .sink { [weak self] settings in
                guard let self else { return }
                self.floatingWidgetController?.setVisible(settings.showFloatingWidget)
                self.updater.setAutoUpdateEnabled(settings.autoUpdateEnabled)
                self.statusBarController?.update(
                    snapshot: self.monitor.snapshot,
                    showPercentage: settings.showPercentageInMenuBar
                )
            }

        let wsCenter = NSWorkspace.shared.notificationCenter
        sleepObserver = wsCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.monitor.pauseForSleep()
            }
        }
        wakeObserver = wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.monitor.resumeFromWake()
                self?.updater.checkForUpdatesIfWeeklyDue()
            }
        }

        monitor.start()
        updater.start(autoUpdateEnabled: monitor.settings.autoUpdateEnabled)
        configureOptionalBenchmarkExit()
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.stop()
        updater.stop()
        let wsCenter = NSWorkspace.shared.notificationCenter
        if let sleepObserver { wsCenter.removeObserver(sleepObserver) }
        if let wakeObserver { wsCenter.removeObserver(wakeObserver) }
    }

    private func toggleFloatingWidget() {
        monitor.updateSettings { settings in
            settings.showFloatingWidget.toggle()
        }
    }

    private func shouldReloadWidgetKit(for snapshot: QuotaSnapshot) -> Bool {
        if snapshot.errorMessage == nil && Date().timeIntervalSince(lastWidgetReloadAt) >= 15 * 60 {
            return true
        }
        return false
    }

    private func configureOptionalBenchmarkExit() {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--benchmark-seconds"),
           idx + 1 < args.count,
           let seconds = Double(args[idx + 1]),
           seconds > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                NSApplication.shared.terminate(nil)
            }
        }
    }
}
