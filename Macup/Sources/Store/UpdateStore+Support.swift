import AppKit
import Foundation
import UserNotifications

/// Pieces of the store that stand on their own: the questions the views ask of it, the removal
/// prompt, the shapes of log markers and error summaries, and what is written to disk. Kept apart so
/// UpdateStore itself stays about the state and what changes it.
extension UpdateStore {
    /// Day-to-day updates exclude installations that belong in review, including saved scan results.
    var visible: [OutdatedPackage] {
        // Packages found before a manager was turned off stay in the list until it is scanned again,
        // so the disabled set is checked here rather than relied on from the last scan.
        let reviewIDs = Set(installations.filter(\.requiresReview).map { $0.package.id })
        return packages.filter {
            settings.isEnabled($0.manager) && !settings.ignoredPackages.contains($0.id)
                && !(settings.hideSystemPackages && $0.isSystem) && !Self.isSelfCask($0) && !reviewIDs.contains($0.id)
        }
    }

    func unignore(id: String) {
        settings.ignoredPackages.remove(id)
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        if parts.count == 2, let m = Manager(rawValue: parts[0]) {
            history.add(ActionRecord(kind: .unignore, manager: m, package: parts[1], detail: "", succeeded: true))
        }
    }

    func isEligible(_ pkg: OutdatedPackage) -> Bool {
        Eligibility.isEligible(
            pkg, minAge: settings.minAgeHours * 3600,
            securityMinAge: settings.securityMinAgeHours * 3600, firstSeen: firstSeen, now: clock)
    }

    func age(of pkg: OutdatedPackage) -> TimeInterval { Eligibility.age(of: pkg, firstSeen: firstSeen) }
    func referenceDate(of pkg: OutdatedPackage) -> Date? { Eligibility.referenceDate(for: pkg, firstSeen: firstSeen) }

    /// MacUp's own Homebrew cask when it is outdated. Only meaningful for Homebrew installs; a direct
    /// install is updated by Sparkle, so a stray cask is ignored there.
    var selfCaskUpdate: OutdatedPackage? {
        guard installSource == .homebrew else { return nil }
        guard let cask = packages.first(where: { $0.manager == .brew && $0.name == "macup" }) else { return nil }
        // Homebrew compares against the version it recorded when it installed, which is not always what
        // is running: a copy replaced by hand is newer than the Caskroom thinks. Never offer an update
        // that the running app already is.
        return Version.isNewer(cask.latest, than: appVersion) ? cask : nil
    }

    static func isSelfCask(_ p: OutdatedPackage) -> Bool { p.manager == .brew && p.name == "macup" }

    var nextAutoUpdate: Date? {
        lastAutoUpdate?.addingTimeInterval(max(1, settings.autoUpdateIntervalHours) * 3600)
    }

    /// The interval starts when a scheduled batch can actually take the update lock.
    var autoUpdateIsDue: Bool {
        guard settings.autoUpdate, !isUpgradingAnything, !isCommandLine else { return false }
        if let nextAutoUpdate, Date() < nextAutoUpdate { return false }
        return hasAutomaticUpdates
    }

    var unattendedUpdates: [OutdatedPackage] {
        batchUpdates.filter { !needsAdmin($0) }
    }

    var hasAutomaticUpdates: Bool {
        !unattendedUpdates.isEmpty || (selfCaskUpdate.map { isEligible($0) && !needsAdmin($0) } ?? false)
    }

    var hiddenSystemCount: Int { settings.hideSystemPackages ? packages.filter(\.isSystem).count : 0 }

    var ignored: [OutdatedPackage] { packages.filter { settings.ignoredPackages.contains($0.id) } }

    var eligible: [OutdatedPackage] {
        visible.filter { isEligible($0) }
    }

    var waiting: [OutdatedPackage] {
        visible.filter { !isEligible($0) }
    }

    /// A batch skips items that need an individual selection or handoff.
    func canBatchUpdate(_ pkg: OutdatedPackage) -> Bool {
        !pkg.manualOnly && !pkg.opensExternally && !updatesInTerminal(pkg)
    }

    var batchUpdates: [OutdatedPackage] {
        eligible.filter { canBatchUpdate($0) }
    }

    var batchWaiting: [OutdatedPackage] { waiting.filter { canBatchUpdate($0) } }
    var individualUpdates: [OutdatedPackage] { visible.filter { !canBatchUpdate($0) } }
    var individualSelfUpdate: OutdatedPackage? { selfCaskUpdate.flatMap { canBatchUpdate($0) ? nil : $0 } }
    var batchSelfUpdate: OutdatedPackage? { selfCaskUpdate.flatMap { canBatchUpdate($0) ? $0 : nil } }
    var updatableCount: Int { batchUpdates.count + (batchSelfUpdate == nil ? 0 : 1) }
    var individualUpdateCount: Int { individualUpdates.count + (individualSelfUpdate == nil ? 0 : 1) }
    var manualUpdatesTitle: String { "Manual Updates (\(individualUpdateCount))" }
    var canUpdateAll: Bool { updatableCount > 0 && !isUpgradingAnything }

    struct UpdateList {
        let ready: [OutdatedPackage]
        let waiting: [OutdatedPackage]
        let selfUpdate: OutdatedPackage?

        var readyCount: Int { ready.count + (selfUpdate == nil ? 0 : 1) }
    }

    var primaryUpdateList: UpdateList {
        settings.combineUpdateLists
            ? UpdateList(ready: eligible, waiting: waiting, selfUpdate: selfCaskUpdate)
            : UpdateList(ready: batchUpdates, waiting: batchWaiting, selfUpdate: batchSelfUpdate)
    }

    var updateAllHelp: String {
        if isUpgradingAnything { return "An update is in progress" }
        if updatableCount == 0 { return "No updates ready for Update All" }
        return "Install all \(updatableCount) ready updates"
    }

    func individualUpdateReason(_ pkg: OutdatedPackage) -> String? {
        if updatesInTerminal(pkg) { return terminalUpdateHelp(pkg) }
        if pkg.opensExternally { return "Opens its own updater" }
        if pkg.manager == .npm && pkg.manualOnly { return "Updates a separate npm prefix" }
        return nil
    }

    func batchUpdateTitle(for manager: Manager, items: [OutdatedPackage]) -> String? {
        let count = items.filter { canBatchUpdate($0) }.count
        guard count > 1 || (manager == .rustup && count == 1) else { return nil }
        return count == items.count ? "Update All" : "Update \(count)"
    }

    /// True while this specific package is being upgraded (a manager-wide lock also covers rustup toolchains).
    func isUpgrading(_ pkg: OutdatedPackage) -> Bool {
        upgrading.contains(pkg.id) || (pkg.manager == .rustup && upgrading.contains(pkg.manager.rawValue))
    }

    func isUpgrading(_ manager: Manager) -> Bool { upgrading.contains(manager.rawValue) }

    var isUpgradingAnything: Bool { !upgrading.isEmpty }

    /// Whether anything is happening that the history pane should be showing a row for.
    var isBusy: Bool { isUpgradingAnything || isScanning || !installing.isEmpty }

    /// Package ids currently being updated. `upgrading` also holds bare manager names, which are the
    /// locks taken while a whole manager runs, not packages.
    private var upgradingPackages: [String] {
        let managers = Set(Manager.allCases.map(\.rawValue))
        return upgrading.filter { !managers.contains($0) }.sorted()
    }

    /// One line for what MacUp is doing, for the row at the top of the history.
    var activityTitle: String {
        Activity.title(
            packages: upgradingPackages, installing: installing,
            managers: upgrading.compactMap(Manager.init(rawValue:)))
    }

    /// How far along, when there is a number worth showing.
    var activityDetail: String? {
        guard isScanning, scanTotal > 0 else { return nil }
        return "\(scanned.count) of \(scanTotal) package managers checked"
    }

    /// Reports of the managers in use. A manager turned off is no longer scanned, so its last report
    /// would otherwise stay on screen for good, macOS updates included now that they start off.
    private var activeReports: [ManagerReport] { reports.filter { settings.isEnabled($0.manager) } }

    /// Managers that failed for reasons other than being offline: these deserve a report.
    var problems: [ManagerReport] { activeReports.filter { $0.status == .error && !$0.isOffline } }

    /// At least one manager could not reach the network in the last scan.
    var isOffline: Bool { activeReports.contains { $0.isOffline } }

    /// An empty package list is only reassuring when the scan itself succeeded.
    var hasScanProblems: Bool { scanError != nil || isOffline || !problems.isEmpty }

    /// Managers that were found on this Mac (anything except "missing").
    var discoveredManagers: [Manager] { reports.filter { $0.status != .missing }.map(\.manager) }

    /// Fixed for the life of the process, and read on every menu bar refresh, so look it up once.
    static let bundleVersion =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    var appVersion: String { Self.bundleVersion }

    /// The version the last scan saw for a manager, for bug reports.
    func version(of manager: Manager) -> String { reports.first { $0.manager == manager }?.version ?? "" }
    func needsAdmin(_ manager: Manager) -> Bool { reports.first { $0.manager == manager }?.needsAdmin ?? false }
    func isInstalling(_ manager: Manager) -> Bool { installing.contains(manager) }
    func failure(for pkg: OutdatedPackage) -> String? { failures[pkg.id] }
    /// Asks before uninstalling. Returns true when the user confirmed.
    static func confirmRemoval(of pkg: OutdatedPackage) -> Bool {
        // Nobody is there to answer a modal in a test or a render, and one raised there would wait for
        // ever rather than fail. Nothing was confirmed, so nothing is removed. See AutomatedRun.
        guard !AutomatedRun.isActive else { return false }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Remove \(pkg.name)?"
        let detail = "This uninstalls \(pkg.name) \(pkg.installed) using \(pkg.manager.title)."
        alert.informativeText = pkg.installation.map { "\(detail)\n\n\($0.path)" } ?? detail
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    nonisolated static func logMarker(manager: Manager, names: [String]) -> String {
        "── \(manager.title): \(names.joined(separator: ", ")) ──"
    }

    /// The most informative lines of a failed command: error lines if any, otherwise the last few lines.
    nonisolated static func errorSummary(_ output: String, status: Int32) -> String {
        if output.contains(sudoWithoutTerminal) { return needsTerminalFailure }
        let lines = output.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("$ ") }
        let errors = lines.filter { $0.localizedCaseInsensitiveContains("error") }
        let picked = (errors.isEmpty ? Array(lines.suffix(3)) : Array(errors.prefix(3)))
        return picked.isEmpty ? "Exited with status \(status)" : picked.joined(separator: "\n")
    }

    struct SavedState: Codable {
        var firstSeen: [String: Date]
        var packages: [OutdatedPackage]
        var reports: [ManagerReport]
        var lastScan: Date?
        var notified: Set<String>
        var lastAutoUpdate: Date?
        var installations: [InstalledItem]?
    }

    // MARK: Notifications

    func notifyIfNeeded() async {
        // Asking for permission in a test or a render never returns, because nothing answers the
        // prompt. See AutomatedRun.
        guard settings.notificationsEnabled, !AutomatedRun.isActive else { return }
        let fresh = eligible.filter { !notified.contains($0.versionKey) }
        guard !fresh.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .badge])) ?? false
        guard granted else { return }
        let content = UNMutableNotificationContent()
        let security = fresh.filter(\.isSecurity).count
        content.title = security > 0 ? "Security updates available" : "Updates available"
        content.body =
            fresh.prefix(4).map { "\($0.name) \($0.latest)" }.joined(separator: ", ")
            + (fresh.count > 4 ? " and \(fresh.count - 4) more" : "")
        try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        notified.formUnion(fresh.map(\.versionKey))
        persist()
    }
}
