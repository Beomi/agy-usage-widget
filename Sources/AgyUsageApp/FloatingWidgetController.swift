#if canImport(AgyUsageCore)
import AgyUsageCore
#endif
import AppKit
import SwiftUI

@MainActor
final class FloatingWidgetController: NSObject, NSWindowDelegate {
    private static let originXKey = "com.beomi.AgyUsageWidget.floatingX"
    private static let originYKey = "com.beomi.AgyUsageWidget.floatingY"

    private let monitor: UsageMonitor
    private var panel: NSPanel?
    private var screenObserver: NSObjectProtocol?

    init(monitor: UsageMonitor) {
        self.monitor = monitor
        super.init()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.ensurePanelOnScreen()
            }
        }
    }

    deinit {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
    }

    func setVisible(_ visible: Bool) {
        if visible {
            showPanel()
        } else {
            hidePanel()
        }
    }

    private func showPanel() {
        if let panel {
            ensurePanelOnScreen()
            panel.orderFront(nil)
            return
        }

        let width: CGFloat = 232
        let height: CGFloat = 116
        let origin = savedOrigin(width: width, height: height)

        let panel = NSPanel(
            contentRect: NSRect(x: origin.x, y: origin.y, width: width, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.delegate = self

        let blurView = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        blurView.material = .hudWindow
        blurView.blendingMode = .behindWindow
        blurView.state = .active
        blurView.wantsLayer = true
        blurView.layer?.cornerRadius = 14
        blurView.layer?.masksToBounds = true

        let hosting = NSHostingView(rootView: FloatingWidgetView(monitor: monitor))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        blurView.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: blurView.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: blurView.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: blurView.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: blurView.bottomAnchor)
        ])

        panel.contentView = blurView
        panel.orderFront(nil)
        self.panel = panel
    }

    private func hidePanel() {
        guard let panel else { return }
        saveOrigin(panel.frame.origin)
        panel.close()
        self.panel = nil
    }

    func windowDidMove(_ notification: Notification) {
        if let panel {
            saveOrigin(panel.frame.origin)
        }
    }

    private func ensurePanelOnScreen() {
        guard let panel else { return }
        let frame = panel.frame
        let resolved = resolvedOrigin(saved: frame.origin, size: frame.size)
        if abs(resolved.x - frame.origin.x) > 0.5 || abs(resolved.y - frame.origin.y) > 0.5 {
            panel.setFrameOrigin(resolved)
            saveOrigin(resolved)
        }
    }

    private func savedOrigin(width: CGFloat, height: CGFloat) -> NSPoint {
        let defaults = UserDefaults.standard
        let size = NSSize(width: width, height: height)
        let saved: NSPoint?
        if defaults.object(forKey: Self.originXKey) != nil,
           defaults.object(forKey: Self.originYKey) != nil {
            saved = NSPoint(
                x: defaults.double(forKey: Self.originXKey),
                y: defaults.double(forKey: Self.originYKey)
            )
        } else {
            saved = nil
        }
        return resolvedOrigin(saved: saved, size: size)
    }

    private func resolvedOrigin(saved: NSPoint?, size: NSSize) -> NSPoint {
        let visibleFrames = NSScreen.screens.map(\.visibleFrame)
        let fallbackFrame = NSScreen.main?.visibleFrame
            ?? visibleFrames.first
            ?? NSRect(x: 0, y: 0, width: 1200, height: 800)

        if let saved {
            let candidate = NSRect(origin: saved, size: size)
            if let bestFrame = bestMatchingVisibleFrame(for: candidate, in: visibleFrames) {
                return clamp(origin: saved, size: size, into: bestFrame)
            }
        }

        let defaultOrigin = NSPoint(
            x: fallbackFrame.maxX - size.width - 20,
            y: fallbackFrame.maxY - size.height - 20
        )
        return clamp(origin: defaultOrigin, size: size, into: fallbackFrame)
    }

    private func bestMatchingVisibleFrame(for rect: NSRect, in visibleFrames: [NSRect]) -> NSRect? {
        var bestFrame: NSRect?
        var bestArea: CGFloat = 0

        for frame in visibleFrames {
            let intersection = rect.intersection(frame)
            guard !intersection.isNull,
                  intersection.width >= 40,
                  intersection.height >= 40 else {
                continue
            }
            let area = intersection.width * intersection.height
            if area > bestArea {
                bestArea = area
                bestFrame = frame
            }
        }
        return bestFrame
    }

    private func clamp(origin: NSPoint, size: NSSize, into visibleFrame: NSRect) -> NSPoint {
        let maxX = max(visibleFrame.minX, visibleFrame.maxX - size.width)
        let maxY = max(visibleFrame.minY, visibleFrame.maxY - size.height)
        return NSPoint(
            x: min(max(origin.x, visibleFrame.minX), maxX),
            y: min(max(origin.y, visibleFrame.minY), maxY)
        )
    }

    private func saveOrigin(_ origin: NSPoint) {
        let defaults = UserDefaults.standard
        defaults.set(origin.x, forKey: Self.originXKey)
        defaults.set(origin.y, forKey: Self.originYKey)
    }
}
