import AppKit
import SwiftUI
import Combine
import CodexUsageCore
#if !SWIFT_PACKAGE
import Sparkle
#endif

@main struct CodexUsageApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var status: NSStatusItem!
    private let popover = NSPopover()
    private var model: UsageModel!
    private var cancellable: AnyCancellable?
    private var appearanceObservation: NSKeyValueObservation?
    private var observers: [NSObjectProtocol] = []
    func applicationDidFinishLaunching(_ notification: Notification) {
        let peers = NSRunningApplication.runningApplications(withBundleIdentifier: "com.kookxiang.CodexUsage")
        if peers.contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) { NSApp.terminate(nil); return }
        model = UsageModel()
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.target = self; status.button?.action = #selector(toggle)
        status.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        status.button?.image = MenuBarIcon.image
        status.button?.imagePosition = .imageLeading
        status.button?.imageScaling = .scaleProportionallyDown
        status.button?.title = " —%"; status.button?.toolTip = "Codex 额度"
        popover.behavior = .transient; popover.animates = true
        updatePopoverAppearance()
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.updatePopoverAppearance() }
        }
        let height = (NSScreen.main?.visibleFrame.height ?? 800) - 45
        var root = ContentView(model: model, maxHeight: height) { [weak self] height in
            self?.popover.contentSize = NSSize(width: 360, height: height)
        }
#if !SWIFT_PACKAGE
        if let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
           Data(base64Encoded: key)?.count == 32 {
            root.softwareUpdates = SoftwareUpdates()
        }
#endif
        let host = NSHostingController(rootView: root)
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host; popover.contentSize = NSSize(width: 360, height: 500)
        cancellable = model.$quotas.sink { [weak self] quotas in
            let quota = quotas.first
            self?.status.button?.title = " " + (quota?.remainingPercent.map { "\(Int($0.rounded()))%" } ?? "—%")
            self?.status.button?.toolTip = quota.map { "Codex · \($0.title)" } ?? "Codex 额度"
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.model.wake() } })
        observers.append(NotificationCenter.default.addObserver(forName: NSNotification.Name.NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.model.wake() } })
        if ProcessInfo.processInfo.arguments.contains("--show") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.toggle() } }
    }
    private func updatePopoverAppearance() {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        popover.appearance = NSAppearance(named: dark ? .vibrantDark : .vibrantLight)
    }
    @objc private func toggle() {
        guard let button = status.button else { return }
        if popover.isShown { popover.performClose(nil) }
        else { NSApp.activate(ignoringOtherApps: true); popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY); popover.contentViewController?.view.window?.makeKey() }
    }
    func applicationWillTerminate(_ notification: Notification) { model?.stop() }
}

#if !SWIFT_PACKAGE
@MainActor
final class SoftwareUpdates: NSObject, ObservableObject, @preconcurrency SPUStandardUserDriverDelegate {
    private(set) lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: nil, userDriverDelegate: self
    )
    @Published private(set) var pendingVersion: String?

    override init() {
        super.init()
        controller.startUpdater()
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if !state.userInitiated { pendingVersion = update.displayVersionString }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        pendingVersion = nil
    }

    func standardUserDriverWillFinishUpdateSession() {
        pendingVersion = nil
    }
}
#endif
