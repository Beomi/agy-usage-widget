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

    init(monitor: UsageMonitor) {
        self.monitor = monitor
        super.init()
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

    private func savedOrigin(width: CGFloat, height: CGFloat) -> NSPoint {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.originXKey) != nil,
           defaults.object(forKey: Self.originYKey) != nil {
            return NSPoint(
                x: defaults.double(forKey: Self.originXKey),
                y: defaults.double(forKey: Self.originYKey)
            )
        }
        let visibleFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        return NSPoint(
            x: visibleFrame.maxX - width - 20,
            y: visibleFrame.maxY - height - 20
        )
    }

    private func saveOrigin(_ origin: NSPoint) {
        let defaults = UserDefaults.standard
        defaults.set(origin.x, forKey: Self.originXKey)
        defaults.set(origin.y, forKey: Self.originYKey)
    }
}
