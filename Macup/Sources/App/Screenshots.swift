import AppKit
import SwiftUI

/// Renders the app's own views with sample data into PNG files, for the website and README.
/// Triggered by launching with MACUP_SCREENSHOTS=<output directory>; the app exits when done.
@MainActor
enum Screenshots {
    static func runIfRequested() -> Bool {
        guard let dir = ProcessInfo.processInfo.environment["MACUP_SCREENSHOTS"], !dir.isEmpty else { return false }
        let url = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let store = UpdateStore.fixture()
        let settings = Preferences.shared
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            capture(
                MenuBarPanel().environment(store).environment(settings),
                size: nil, dark: dark, to: url.appendingPathComponent("menubar-\(suffix).png"))
            // The real window uses an AppKit split view, which needs on-screen layout; the same two panes side by side.
            capture(
                HStack(spacing: 0) {
                    UpdatesView().frame(width: 430)
                    Divider()
                    HistoryView()
                }.environment(store).environment(settings),
                size: CGSize(width: 900, height: 540), dark: dark,
                to: url.appendingPathComponent("window-\(suffix).png"))
            capture(
                SettingsView().environment(store).environment(settings),
                size: CGSize(width: 520, height: 700), dark: dark,
                to: url.appendingPathComponent("settings-\(suffix).png"))
            capture(
                InstallationsView(scope: .constant(.all)).environment(store).environment(settings),
                size: CGSize(width: 900, height: 620), dark: dark,
                to: url.appendingPathComponent("installations-\(suffix).png"))
        }
        NSApp.terminate(nil)
        return true
    }

    /// Hosts the view in a real (offscreen) window and caches its display: unlike ImageRenderer this draws
    /// AppKit-backed controls such as buttons, forms and split views.
    private static func capture<V: View>(_ view: V, size: CGSize?, dark: Bool, to url: URL) {
        // The background is drawn by the view itself so it resolves in the view's appearance (light or dark).
        let hosting = NSHostingView(
            rootView: view.background(Color(nsColor: size == nil ? .underPageBackgroundColor : .windowBackgroundColor)))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size ?? CGSize(width: 320, height: 600)),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.isOpaque = true
        window.contentView = hosting
        if size == nil {
            hosting.layoutSubtreeIfNeeded()
            let fit = hosting.fittingSize
            window.setContentSize(CGSize(width: 320, height: max(fit.height, 200)))
        }
        window.orderBack(nil)  // real layout pass; the window stays behind everything and closes right away
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        guard let content = window.contentView, let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds)
        else {
            window.close()
            return
        }
        content.cacheDisplay(in: content.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: url) }
        window.close()
    }
}

extension UpdateStore {
    /// A store filled with representative packages, no scanning, for screenshots and previews.
    static func fixture() -> UpdateStore {
        let store = UpdateStore(persist: false)
        let now = Date()
        func pkg(
            _ m: Manager, _ name: String, _ from: String, _ to: String, kind: String = "formula",
            ago: (released: Double, updated: Double), advisories: [String] = []
        ) -> OutdatedPackage {
            var p = OutdatedPackage(manager: m, name: name, installed: from, latest: to, kind: kind, extra: "")
            p.releaseDate = now.addingTimeInterval(-ago.released * 86_400)
            p.dateSource = .registry
            p.updatedAt = now.addingTimeInterval(-ago.updated * 86_400)
            p.advisories = advisories
            return p
        }
        store.loadFixture(
            reports: Manager.allCases.map {
                ManagerReport(
                    manager: $0,
                    status: [.macos, .brew, .npm, .bun, .pip, .uv, .cargo, .rustup, .gem, .tools].contains($0)
                        ? .ok : .missing, message: "")
            },
            packages: [
                pkg(.brew, "ghostty", "1.2.3", "1.3.1", kind: "cask", ago: (6, 40)),
                pkg(.brew, "jq", "1.7.1", "1.8.2", ago: (12, 120)),
                pkg(.npm, "npm", "10.9.7", "12.0.2", kind: "global", ago: (30, 200)),
                pkg(.npm, "corepack", "0.34.6", "0.36.0", kind: "global", ago: (9, 200)),
                pkg(.bun, "wrangler", "4.91.0", "4.129.0", kind: "global", ago: (2, 65)),
                pkg(.uv, "modal", "1.5.4", "1.5.5", kind: "tool", ago: (8, 18)),
                pkg(
                    .cargo, "cargo-nextest", "0.9.67", "0.9.143", kind: "crate", ago: (35, 400),
                    advisories: ["RUSTSEC-2026-0012"]),
                pkg(
                    .rustup, "stable-aarch64-apple-darwin", "1.93.0", "1.98.1", kind: "toolchain", ago: (5, 230)),
                pkg(.tools, "uv", "0.7.8", "0.12.10", kind: "tool", ago: (4, 470)),
                pkg(.npm, "happy", "1.1.8", "1.2.3", kind: "global", ago: (0.4, 3)),
            ],
            log:
                "── Homebrew: jq ──\n$ brew upgrade -- jq\n==> Upgrading jq 1.7.1 -> 1.8.2\n🍺  /opt/homebrew/Cellar/jq/1.8.2: 21 files, 1.4MB\n✓ done\n"
        )
        let items = installationFixtures()
        store.loadFixture(reports: store.reports, packages: store.packages, log: store.log, installations: items)
        return store
    }

    private static func installationFixtures() -> [InstalledItem] {
        let prefix = "/Users/developer/.local/share/node/v22.22.2"
        return [
            InstalledItem(
                manager: .npm, name: "TypeScript", version: "5.9.0",
                reference: .init(
                    path: prefix + "/lib/node_modules/typescript", root: prefix, owner: "npm",
                    update: .init(
                        executable: prefix + "/bin/npm", arguments: ["install", "--global", "typescript@latest"],
                        manualOnly: false),
                    remove: .init(executable: prefix + "/bin/npm", arguments: ["uninstall", "--global", "typescript"])),
                latest: "6.0.0", note: "Current npm prefix"),
            InstalledItem(
                manager: .npm, name: "TypeScript", version: "4.7.4",
                reference: .init(
                    path: "/usr/local/lib/node_modules/typescript", root: "/usr/local", owner: "npm",
                    remove: .init(
                        executable: prefix + "/bin/npm",
                        arguments: ["uninstall", "--global", "--prefix", "/usr/local", "typescript"])),
                state: .orphaned, note: "No command link in this prefix; may be a leftover installation"),
            InstalledItem(
                manager: .apps, name: "Example App", version: "1.0",
                reference: .init(
                    path: "/Applications/Example App.app", root: "/Applications", owner: "Vendor",
                    update: .init(kind: .openApp, executable: "/Applications/Example App.app", title: "Open App")),
                state: .manual, note: "Uses the vendor's updater"),
            InstalledItem(
                manager: .runtimes, name: "Node.js 22", version: "22.22.2",
                reference: .init(
                    path: prefix + "/bin/node", root: prefix, owner: "Node.js distribution",
                    update: .init(
                        kind: .nodePatch, executable: prefix + "/bin/node", arguments: ["22.23.5", "arm64"],
                        title: "Update Runtime")),
                latest: "22.23.5", note: "Keeps this Node major and npm prefix"),
        ]
    }
}
