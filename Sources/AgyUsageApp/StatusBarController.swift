#if canImport(AgyUsageCore)
import AgyUsageCore
#endif
import AppKit
import SwiftUI

@MainActor
final class StatusBarController: NSObject, NSPopoverDelegate {
    private let statusItem: NSStatusItem
    private let monitor: UsageMonitor
    private let updater: AutoUpdateController
    private let onToggleFloatingWidget: () -> Void
    private let onQuit: () -> Void
    private var popover: NSPopover?
    private var openSettingsOnNextShow = false

    init(
        monitor: UsageMonitor,
        updater: AutoUpdateController,
        onToggleFloatingWidget: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.monitor = monitor
        self.updater = updater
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

        let primaryBucket = snapshot?.headlineBucket
        let secondaryBucket = snapshot?.secondaryHeadlineBucket
        let hasError = snapshot?.errorMessage != nil && (snapshot?.groups.isEmpty ?? true)

        if let primary = primaryBucket, let secondary = secondaryBucket {
            button.image = drawDualGaugeImage(
                outerFraction: primary.remainingFraction,
                innerFraction: secondary.remainingFraction,
                topPercent: primary.remainingPercent,
                bottomPercent: secondary.remainingPercent,
                showPercentage: showPercentage
            )
            button.title = ""
        } else {
            button.image = drawGaugeImage(fraction: primaryBucket?.remainingFraction, hasError: hasError)
            if showPercentage {
                if let percent = primaryBucket?.remainingPercent {
                    button.title = " \(percent)%"
                } else {
                    button.title = " --%"
                }
            } else {
                button.title = ""
            }
        }

        if let primary = primaryBucket {
            let primaryReset = primary.formattedResetCountdown().map { " (resets \($0))" } ?? ""
            if let secondary = secondaryBucket {
                let secondaryReset = secondary.formattedResetCountdown().map { " (resets \($0))" } ?? ""
                button.toolTip = "Agy Usage: \(primary.label) \(primary.remainingPercent)%\(primaryReset) | \(secondary.label) \(secondary.remainingPercent)%\(secondaryReset)"
            } else {
                button.toolTip = "Agy Usage: \(primary.label) \(primary.remainingPercent)% left\(primaryReset)"
            }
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
            updater: updater,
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

    private func drawDualGaugeImage(
        outerFraction: Double,
        innerFraction: Double,
        topPercent: Int,
        bottomPercent: Int,
        showPercentage: Bool
    ) -> NSImage {
        let height: CGFloat = 20
        let ringSize: CGFloat = 18
        let gap: CGFloat = 3.5
        let labelValueGap: CGFloat = 2.5

        let topLabel = "5h" as NSString
        let bottomLabel = "W" as NSString
        let topValue = "\(topPercent)%" as NSString
        let bottomValue = "\(bottomPercent)%" as NSString

        let topLabelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 7.5, weight: .medium),
            .foregroundColor: NSColor.labelColor.withAlphaComponent(0.60)
        ]
        let bottomLabelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 7.5, weight: .medium),
            .foregroundColor: NSColor.labelColor.withAlphaComponent(0.52)
        ]
        let topValueAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .semibold),
            .foregroundColor: NSColor.labelColor
        ]
        let bottomValueAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .medium),
            .foregroundColor: NSColor.labelColor.withAlphaComponent(0.76)
        ]

        let topLabelSize = showPercentage ? topLabel.size(withAttributes: topLabelAttrs) : .zero
        let bottomLabelSize = showPercentage ? bottomLabel.size(withAttributes: bottomLabelAttrs) : .zero
        let topValueSize = showPercentage ? topValue.size(withAttributes: topValueAttrs) : .zero
        let bottomValueSize = showPercentage ? bottomValue.size(withAttributes: bottomValueAttrs) : .zero

        let labelColWidth = showPercentage ? ceil(max(topLabelSize.width, bottomLabelSize.width)) : 0
        let valueColWidth = showPercentage ? ceil(max(topValueSize.width, bottomValueSize.width)) : 0
        let totalWidth = showPercentage ? (ringSize + gap + labelColWidth + labelValueGap + valueColWidth) : ringSize

        let image = NSImage(size: NSSize(width: totalWidth, height: height), flipped: false) { _ in
            let center = NSPoint(x: ringSize / 2.0, y: height / 2.0)

            // Outer ring: 5h
            let outerRadius: CGFloat = 7.2
            let outerLineWidth: CGFloat = 2.0
            NSColor.labelColor.withAlphaComponent(0.24).setStroke()
            let outerTrack = NSBezierPath()
            outerTrack.appendArc(withCenter: center, radius: outerRadius, startAngle: 0, endAngle: 360)
            outerTrack.lineWidth = outerLineWidth
            outerTrack.stroke()

            let clampedOuter = min(max(outerFraction, 0.02), 1.0)
            NSColor.labelColor.setStroke()
            let outerArc = NSBezierPath()
            outerArc.appendArc(
                withCenter: center,
                radius: outerRadius,
                startAngle: 90,
                endAngle: 90 - CGFloat(clampedOuter * 360.0),
                clockwise: true
            )
            outerArc.lineWidth = outerLineWidth
            outerArc.lineCapStyle = .round
            outerArc.stroke()

            // Inner ring: Weekly
            let innerRadius: CGFloat = 3.8
            let innerLineWidth: CGFloat = 1.8
            NSColor.labelColor.withAlphaComponent(0.20).setStroke()
            let innerTrack = NSBezierPath()
            innerTrack.appendArc(withCenter: center, radius: innerRadius, startAngle: 0, endAngle: 360)
            innerTrack.lineWidth = innerLineWidth
            innerTrack.stroke()

            let clampedInner = min(max(innerFraction, 0.02), 1.0)
            NSColor.labelColor.withAlphaComponent(0.72).setStroke()
            let innerArc = NSBezierPath()
            innerArc.appendArc(
                withCenter: center,
                radius: innerRadius,
                startAngle: 90,
                endAngle: 90 - CGFloat(clampedInner * 360.0),
                clockwise: true
            )
            innerArc.lineWidth = innerLineWidth
            innerArc.lineCapStyle = .round
            innerArc.stroke()

            if showPercentage {
                let labelRightX = ringSize + gap + labelColWidth
                let valueRightX = labelRightX + labelValueGap + valueColWidth

                // Non-flipped coordinates (y=0 at bottom, y=height at top)
                let topValueY = height - topValueSize.height + 0.5
                let bottomValueY: CGFloat = -0.5

                let topLabelY = topValueY + (topValueSize.height - topLabelSize.height) / 2.0 - 0.3
                let bottomLabelY = bottomValueY + (bottomValueSize.height - bottomLabelSize.height) / 2.0 - 0.3

                topLabel.draw(
                    at: NSPoint(x: labelRightX - topLabelSize.width, y: topLabelY),
                    withAttributes: topLabelAttrs
                )
                bottomLabel.draw(
                    at: NSPoint(x: labelRightX - bottomLabelSize.width, y: bottomLabelY),
                    withAttributes: bottomLabelAttrs
                )
                topValue.draw(
                    at: NSPoint(x: valueRightX - topValueSize.width, y: topValueY),
                    withAttributes: topValueAttrs
                )
                bottomValue.draw(
                    at: NSPoint(x: valueRightX - bottomValueSize.width, y: bottomValueY),
                    withAttributes: bottomValueAttrs
                )
            }

            return true
        }
        image.isTemplate = true
        return image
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
