import SwiftUI

struct MacupApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var store = UpdateStore.shared
    @State private var settings = Preferences.shared
    @State private var installationScope: InstallationsView.Scope = .all
    @State private var updateScope: UpdatesView.Scope = .updates

    init() {
        if !AutomatedRun.isActive { UpdateStore.shared.start() }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarPanel(installationScope: $installationScope, updateScope: $updateScope)
                .environment(store)
                .environment(settings)
        } label: {
            MenuBarLabel(updates: store.primaryUpdateList.readyCount, showCount: settings.showMenuBarCount)
        }
        .menuBarExtraStyle(.window)

        Window("MacUp", id: "main") {
            MainWindowView(installationScope: $installationScope, updateScope: $updateScope)
                .environment(store)
                .environment(settings)
        }
        .defaultSize(width: 760, height: 520)

        Window("Installations", id: "installations") {
            InstallationsView(scope: $installationScope)
                .environment(store)
        }
        .defaultSize(width: 900, height: 620)

        Settings {
            SettingsView()
                .environment(store)
                .environment(settings)
        }
        .defaultSize(width: 640, height: 620)
        .windowResizability(.contentMinSize)
    }
}

/// Opens the setup window on the first launch, and switches the app between menu-bar-only and regular
/// mode: a menu bar agent has no application menu, so while a window is open MacUp becomes a regular app
/// (name and menus in the menu bar, Dock icon) and returns to the menu bar when the last window closes.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if Screenshots.runIfRequested() { return }
        DockIcon.followSystemAppearance()
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(windowChanged), name: NSWindow.didBecomeKeyNotification, object: nil)
        center.addObserver(self, selector: #selector(windowChanged), name: NSWindow.willCloseNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(changedElsewhere), name: UpdateStore.changedElsewhere, object: nil)
        if !Preferences.shared.hasOnboarded {
            OnboardingWindow.show(store: UpdateStore.shared, settings: Preferences.shared)
        }
    }

    /// `macup` in a terminal checked, updated or ignored something: show it, and do not save over it.
    @objc private func changedElsewhere(_ note: Notification) {
        DispatchQueue.main.async { UpdateStore.shared.reloadFromDisk() }
    }

    @objc private func windowChanged(_ note: Notification) {
        // Decide after the closing window is gone from the list.
        DispatchQueue.main.async {
            let open = NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) && !($0 is NSPanel) }
            let wanted: NSApplication.ActivationPolicy = open ? .regular : .accessory
            if NSApp.activationPolicy() != wanted {
                NSApp.setActivationPolicy(wanted)
                if open { NSApp.activate(ignoringOtherApps: true) }
                DockIcon.refresh()
            }
        }
    }
}

struct MenuBarLabel: View {
    let updates: Int
    let showCount: Bool

    /// Bumped when the displays change or the Mac wakes. The menu bar draws the label for the bar as it is at
    /// that moment and nothing draws it again, so after a wake or a display change it could stay cropped at the
    /// top and bottom until the app was relaunched. A new identity draws it again, and `symbol` re-reads the
    /// bar's thickness.
    @State private var redraws = 0

    var body: some View {
        HStack(spacing: 3) {
            // Fill the icon when the menu bar list has updates ready.
            // An NSImage template symbol keeps the exact point size; SwiftUI's Image scales status item glyphs down.
            Image(nsImage: Self.symbol(updates > 0 ? "arrow.up.circle.fill" : "arrow.up.circle"))
            if updates > 0 && showCount {
                Text("\(updates)")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
        }
        .id(redraws)
        .help(updates == 0 ? "No updates ready" : "\(updates) update\(updates == 1 ? "" : "s") ready")
        .onReceive(Self.screensChanged) { _ in redraws += 1 }
        .onReceive(Self.didWake) { _ in redraws += 1 }
        .onReceive(Self.screensDidWake) { _ in redraws += 1 }
    }

    private static let screensChanged = NotificationCenter.default.publisher(
        for: NSApplication.didChangeScreenParametersNotification)
    private static let didWake = NSWorkspace.shared.notificationCenter.publisher(
        for: NSWorkspace.didWakeNotification)
    private static let screensDidWake = NSWorkspace.shared.notificationCenter.publisher(
        for: NSWorkspace.screensDidWakeNotification)

    private static func symbol(_ name: String) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)!.withSymbolConfiguration(config)!
        // At 18 points the symbol's image is 22 points tall, the full thickness of the menu bar, but the bar
        // only draws within a point of each edge, so the circle came out flattened at the top and bottom.
        // Scale it down to fit when it is too tall.
        let maxHeight = NSStatusBar.system.thickness - 2
        if image.size.height > maxHeight {
            let scale = maxHeight / image.size.height
            image.size = NSSize(width: image.size.width * scale, height: maxHeight)
        }
        image.isTemplate = true
        return image
    }
}
