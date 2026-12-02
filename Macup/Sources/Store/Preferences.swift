import Foundation
import Observation
import ServiceManagement

/// User preferences. Defaults are chosen so the app works with zero configuration.
@Observable @MainActor
final class Preferences {
    /// MACUP_DEFAULTS_SUITE points a test run at settings of its own, so it never changes the real ones.
    static let shared = Preferences(
        defaults: ProcessInfo.processInfo.environment["MACUP_DEFAULTS_SUITE"].flatMap(UserDefaults.init(suiteName:))
            ?? .standard)
    private let d: UserDefaults

    /// Regular updates are shown once the release is at least this old (hours). Default: 1 day.
    var minAgeHours: Double { didSet { d.set(minAgeHours, forKey: "minAgeHours") } }
    /// Security updates are shown once the release is at least this old (hours). Default: 4 hours.
    var securityMinAgeHours: Double { didSet { d.set(securityMinAgeHours, forKey: "securityMinAgeHours") } }
    /// Background scan interval (hours). Default: 6 hours.
    var checkIntervalHours: Double { didSet { d.set(checkIntervalHours, forKey: "checkIntervalHours") } }
    /// Include Homebrew casks that update themselves (brew outdated --greedy).
    var brewGreedy: Bool { didSet { d.set(brewGreedy, forKey: "brewGreedy") } }
    var notificationsEnabled: Bool { didSet { d.set(notificationsEnabled, forKey: "notificationsEnabled") } }
    /// Install ready updates without being asked. Off by default: updating is the user's decision, and
    /// only what has passed the minimum age is ever installed.
    var autoUpdate: Bool { didSet { d.set(autoUpdate, forKey: "autoUpdate") } }
    /// How much time must pass between automatic runs (hours). Default: a day.
    var autoUpdateIntervalHours: Double { didSet { d.set(autoUpdateIntervalHours, forKey: "autoUpdateIntervalHours") } }
    var disabledManagers: Set<Manager> {
        didSet { d.set(disabledManagers.map(\.rawValue).sorted(), forKey: "disabledManagers") }
    }
    /// Package ids ("manager:name") the user never wants to see, e.g. stub crates that cannot be upgraded.
    var ignoredPackages: Set<String> { didSet { d.set(ignoredPackages.sorted(), forKey: "ignoredPackages") } }
    /// Scoped installation ids the user chose to keep out of the review queue.
    var keptInstallations: Set<String> { didSet { d.set(keptInstallations.sorted(), forKey: "keptInstallations") } }
    /// Hide packages that belong to macOS itself (system Ruby gems, Xcode Python). Default: on.
    var hideSystemPackages: Bool { didSet { d.set(hideSystemPackages, forKey: "hideSystemPackages") } }
    /// List macOS and Apple app updates from Software Update. Default: off, since System Settings
    /// already announces them and MacUp can only hand them off there.
    var showMacOSUpdates: Bool { didSet { d.set(showMacOSUpdates, forKey: "showMacOSUpdates") } }
    var hasOnboarded: Bool { didSet { d.set(hasOnboarded, forKey: "hasOnboarded") } }
    /// Show the number of ready updates next to the menu bar icon. Default: on.
    var showMenuBarCount: Bool { didSet { d.set(showMenuBarCount, forKey: "showMenuBarCount") } }
    /// Show manual updates alongside batch updates by default.
    var combineUpdateLists: Bool { didSet { d.set(combineUpdateLists, forKey: "combineUpdateLists") } }
    /// Commands the user put in place of the built-in ones, keyed "<phase>_<manager>" e.g. "check_npm".
    /// Empty for anything left alone, which is the normal case.
    var commandOverrides: [String: String] { didSet { d.set(commandOverrides, forKey: "commandOverrides") } }

    /// Mirrors SMAppService; a failed registration snaps the toggle back instead of lying.
    var launchAtLogin: Bool {
        didSet {
            guard launchAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("Launch at login failed: \(error)")
                launchAtLogin = SMAppService.mainApp.status == .enabled
            }
        }
    }

    /// The defaults below are the product's answer to "what should MacUp do before anyone configures
    /// it", so they are worth pinning down. `defaults` exists to let a test read them from an empty
    /// domain; everything in the app uses `shared`.
    init(defaults: UserDefaults = .standard) {
        d = defaults
        minAgeHours = d.object(forKey: "minAgeHours") as? Double ?? 24
        securityMinAgeHours = d.object(forKey: "securityMinAgeHours") as? Double ?? 4
        checkIntervalHours = d.object(forKey: "checkIntervalHours") as? Double ?? 6
        brewGreedy = d.bool(forKey: "brewGreedy")
        notificationsEnabled = d.object(forKey: "notificationsEnabled") as? Bool ?? true
        autoUpdate = d.bool(forKey: "autoUpdate")
        autoUpdateIntervalHours = d.object(forKey: "autoUpdateIntervalHours") as? Double ?? 24
        disabledManagers = Set((d.stringArray(forKey: "disabledManagers") ?? []).compactMap(Manager.init(rawValue:)))
        ignoredPackages = Set(d.stringArray(forKey: "ignoredPackages") ?? [])
        keptInstallations = Set(d.stringArray(forKey: "keptInstallations") ?? [])
        hideSystemPackages = d.object(forKey: "hideSystemPackages") as? Bool ?? true
        showMacOSUpdates = d.bool(forKey: "showMacOSUpdates")
        hasOnboarded = d.bool(forKey: "hasOnboarded")
        launchAtLogin = SMAppService.mainApp.status == .enabled
        showMenuBarCount = d.object(forKey: "showMenuBarCount") as? Bool ?? true
        combineUpdateLists = d.object(forKey: "combineUpdateLists") as? Bool ?? true
        commandOverrides = d.dictionary(forKey: "commandOverrides") as? [String: String] ?? [:]
    }

    var enabledManagers: [Manager] { Manager.allCases.filter(isEnabled) }

    /// macOS updates have their own preference, off by default; every other manager is on unless turned off.
    func isEnabled(_ manager: Manager) -> Bool {
        manager == .macos ? showMacOSUpdates : !disabledManagers.contains(manager)
    }

    func setEnabled(_ manager: Manager, _ on: Bool) {
        if manager == .macos {
            showMacOSUpdates = on
        } else if on {
            disabledManagers.remove(manager)
        } else {
            disabledManagers.insert(manager)
        }
    }

    /// Writes now: a command-line run exits straight after changing a setting.
    func flush() { d.synchronize() }

    /// Ignored packages are the one preference the command line changes; read them again after it has.
    func reloadIgnored() {
        let saved = Set(d.stringArray(forKey: "ignoredPackages") ?? [])
        if saved != ignoredPackages { ignoredPackages = saved }
    }

    func threshold(for pkg: OutdatedPackage) -> TimeInterval {
        (pkg.isSecurity ? securityMinAgeHours : minAgeHours) * 3600
    }
}
