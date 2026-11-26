#if canImport(AgyUsageCore)
import AgyUsageCore
#endif
import AppKit
import SwiftUI

@MainActor
final class StatusBarController: NSObject, NSPopoverDelegate {
    private let statusItem: NSStatusItem
    private let monitor: UsageMonitor
    private let onToggleFloatingWidget: () -> Void
    private let onQuit: () -> Void
    private var popover: NSPopover?
    private var openSettingsOnNextShow = false

    init(
        monitor: UsageMonitor,
        onToggleFloatingWidget: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.monitor = monitor
        self.onToggleFloatingWidget = onToggleFloatingWidget
        self.onQuit = onQuit
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(handleStatusButtonClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        }
        update(snapshot: monitor.snapshot, showPercentage: monitor.settings.showPercentageInMenuBar)
    }

    func update(snapshot: QuotaSnapshot?, showPercentage: Bool) {
        guard let button = statusItem.button else { return }

        let fraction = snapshot?.headlineBucket?.remainingFraction
        let hasError = snapshot?.errorMessage != nil && (snapshot?.groups.isEmpty ?? true)
        button.image = drawGaugeImage(fraction: fraction, hasError: hasError)

        if showPercentage {
            if let percent = snapshot?.headlinePercent {
                button.title = " \(percent)%"
            } else {
                button.title = " --%"
            }
        } else {
            button.title = ""
        }

        if let bucket = snapshot?.headlineBucket {
            let reset = bucket.formattedResetCountdown().map { " (resets \($0))" } ?? ""
            button.toolTip = "Agy Usage: \(bucket.label) \(bucket.remainingPercent)% left\(reset)"
        } else if let err = snapshot?.errorMessage {
            button.toolTip = "Agy Usage: \(err)"
        } else {
            button.toolTip = "Agy Usage Viewer"
        }
    }

    @objc private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            showContextMenu(from: sender)
            return
        }
        togglePopover(from: sender)
    }

    private func togglePopover(from button: NSStatusBarButton) {
        if let popover, popover.isShown {
            popover.performClose(nil)
            return
        }
        showPopover(from: button, initialSettingsTab: false)
    }

    private func showPopover(from button: NSStatusBarButton, initialSettingsTab: Bool) {
        let pop: NSPopover
        if let existing = popover {
            pop = existing
        } else {
            let created = NSPopover()
            created.behavior = .transient
            created.animates = true
            created.contentSize = NSSize(width: 312, height: 370)
            created.delegate = self
            popover = created
            pop = created
        }

        let showSettings = initialSettingsTab || openSettingsOnNextShow
        openSettingsOnNextShow = false

        let rootView = PopoverView(
            monitor: monitor,
            initialShowSettings: showSettings,
            onToggleFloatingWidget: onToggleFloatingWidget,
            onQuit: onQuit
        )
        pop.contentViewController = NSHostingController(rootView: rootView)
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
    }

    func popoverDidClose(_ notification: Notification) {
        // Release SwiftUI hosting tree immediately when popover closes to keep idle RAM < 50 MB.
        popover?.contentViewController = nil
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        let refreshItem = NSMenuItem(title: "Refresh Now", action: #selector(menuRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let floatingTitle = monitor.settings.showFloatingWidget
            ? "Hide Floating Widget"
            : "Show Floating Widget"
        let floatingItem = NSMenuItem(title: floatingTitle, action: #selector(menuToggleFloating), keyEquivalent: "w")
        floatingItem.target = self
        menu.addItem(floatingItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: "Quit Agy Usage", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuRefresh() {
        monitor.refreshNow()
    }

    @objc private func menuToggleFloating() {
        onToggleFloatingWidget()
    }

    @objc private func menuOpenSettings() {
        guard let button = statusItem.button else { return }
        if let popover, popover.isShown {
            popover.performClose(nil)
        }
        showPopover(from: button, initialSettingsTab: true)
    }

    @objc private func menuQuit() {
        onQuit()
    }

    private func drawGaugeImage(fraction: Double?, hasError: Bool) -> NSImage {
        let size = NSSize(width: 16, height: 16)
        let image = NSImage(size: size, flipped: false) { rect in
            let lineWidth: CGFloat = 2.0
            let insetRect = rect.insetBy(dx: 2.2, dy: 2.2)
            let center = NSPoint(x: insetRect.midX, y: insetRect.midY)
            let radius = min(insetRect.width, insetRect.height) / 2.0

            NSColor.labelColor.withAlphaComponent(0.24).setStroke()
            let track = NSBezierPath()
            track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
            track.lineWidth = lineWidth
            track.stroke()

            if let fraction {
                let clamped = min(max(fraction, 0.02), 1.0)
                let startAngle: CGFloat = 90
                let endAngle: CGFloat = 90 - CGFloat(clamped * 360.0)
                NSColor.labelColor.setStroke()
                let arc = NSBezierPath()
                arc.appendArc(withCenter: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
                arc.lineWidth = lineWidth
                arc.lineCapStyle = .round
                arc.stroke()
            } else if hasError {
                let dotRect = NSRect(x: center.x - 1.5, y: center.y - 1.5, width: 3, height: 3)
                NSColor.labelColor.setFill()
                NSBezierPath(ovalIn: dotRect).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
