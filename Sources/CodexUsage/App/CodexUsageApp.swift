import AppKit
import SwiftUI
import Combine
import UserNotifications
import OSLog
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
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private var status: NSStatusItem!
    private let popover = NSPopover()
    private var model: UsageModel!
    private var cancellable: AnyCancellable?
    private var forecastSubscription: AnyCancellable?
    private var appearanceObservation: NSKeyValueObservation?
    private var observers: [NSObjectProtocol] = []
    func applicationDidFinishLaunching(_ notification: Notification) {
        let peers = NSRunningApplication.runningApplications(withBundleIdentifier: "com.kookxiang.CodexUsage")
        if peers.contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) { NSApp.terminate(nil); return }
        model = UsageModel()
        if Bundle.main.bundleURL.pathExtension == "app" {
            let center = UNUserNotificationCenter.current()
            center.delegate = self
            let notifier = ResetSignalNotifier()
            forecastSubscription = model.$resetForecast
                .removeDuplicates()
                .sink { forecast in
                    Task { await notifier.update(forecast) }
                }
        }
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.target = self; status.button?.action = #selector(toggle)
        status.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        status.button?.image = MenuBarIcon.image
        status.button?.imagePosition = .imageLeading
        status.button?.imageScaling = .scaleProportionallyDown
        status.button?.title = " —%"; status.button?.toolTip = "Codex 额度"
        popover.behavior = .transient; popover.animates = true
        popover.hasFullSizeContent = true
        updatePopoverAppearance()
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.updatePopoverAppearance() }
        }
        let height = (NSScreen.main?.visibleFrame.height ?? 800) - 45
        var root = ContentView(model: model, maxHeight: height)
#if !SWIFT_PACKAGE
        if let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
           Data(base64Encoded: key)?.count == 32 {
            root.softwareUpdates = SoftwareUpdates()
        }
#endif
        let host = PopoverHost(rootView: root)
        host.popover = popover
        host.sizingOptions = [.intrinsicContentSize]
        popover.contentViewController = host
        popover.contentSize = host.view.intrinsicContentSize
        cancellable = model.$quotas.sink { [weak self] quotas in
            let quota = quotas.first
            self?.status.button?.title = " " + (quota?.remainingPercent.map { "\(Int($0.rounded()))%" } ?? "—%")
            self?.status.button?.toolTip = quota.map { "Codex · \($0.title)" } ?? "Codex 额度"
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.model.wake() } })
        observers.append(NotificationCenter.default.addObserver(forName: NSNotification.Name.NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.model.wake() } })
        if ProcessInfo.processInfo.arguments.contains("--show") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.toggle() } }
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        await MainActor.run { if !popover.isShown { toggle() } }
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

@MainActor
private final class PopoverHost: NSHostingController<ContentView> {
    weak var popover: NSPopover?

    override func viewDidLayout() {
        super.viewDidLayout()
        guard let popover, let window = view.window else { return }
        var size = view.intrinsicContentSize
        // Older SDKs add the safe area outside contentSize even for full-size popovers.
        // Use the fixed panel width to detect this while the height is animating.
        if window.frame.width > popover.contentSize.width {
            let insets = view.safeAreaInsets
            size.width -= insets.left + insets.right
            size.height -= insets.top + insets.bottom
        }
        guard size.width > 0, size.height > 0, size != popover.contentSize else { return }
        popover.contentSize = size
    }
}

@MainActor
final class ResetSignalNotifier {
    private let defaults: UserDefaults
    private let authorize: () async throws -> Bool
    private let deliver: (ResetSignal) async throws -> Void
    private var latest: ResetForecast?
    private var inFlight = Set<String>()
    private let historyKey = "notifiedOfficialResetPosts"

    init(defaults: UserDefaults = .standard,
         authorize: @escaping () async throws -> Bool = {
             try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
         },
         deliver: @escaping (ResetSignal) async throws -> Void = { signal in
             let content = UNMutableNotificationContent()
             content.title = "Codex · " + signal.kind.title
             content.body = [UsageFormat.resetTime(signal, now: Date()),
                             signal.score.map { "概率 \($0.formatted())%" }, "原文「" + signal.quote + "」"]
                 .compactMap { $0 }.joined(separator: "  ")
             try await UNUserNotificationCenter.current().add(
                 UNNotificationRequest(identifier: "official-reset-" + signal.id, content: content, trigger: nil))
         }) {
        self.defaults = defaults
        self.authorize = authorize
        self.deliver = deliver
    }

    func update(_ forecast: ResetForecast?) async {
        latest = forecast
        let history = defaults.dictionary(forKey: historyKey) ?? [:]
        let pending = (forecast?.notificationSignals(at: Date()) ?? []).map(\.id)
            .filter { history[$0] == nil && !inFlight.contains($0) }
        guard !pending.isEmpty else { return }
        inFlight.formUnion(pending)
        defer { inFlight.subtract(pending) }
        do {
            guard try await authorize() else { return }
            for id in pending {
                if let current = latest?.notificationSignals(at: Date()).first(where: { $0.id == id }) {
                    await notify(current)
                }
            }
        } catch {
            Logger(subsystem: "com.kookxiang.CodexUsage", category: "notifications")
                .error("Reset notification permission failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func notify(_ current: ResetSignal) async {
        do {
            try await deliver(current)
            // The parser accepts posts up to seven days old. Keep their IDs for that whole period.
            let cutoff = Date().addingTimeInterval(-7 * 86400).timeIntervalSince1970
            var history = (defaults.dictionary(forKey: historyKey) as? [String: Double] ?? [:])
                .filter { $0.value >= cutoff }
            history[current.id] = current.postedAt.timeIntervalSince1970
            defaults.set(history, forKey: historyKey)
        } catch {
            Logger(subsystem: "com.kookxiang.CodexUsage", category: "notifications")
                .error("Reset notification failed: \(error.localizedDescription, privacy: .public)")
        }
    }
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
