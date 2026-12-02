import SwiftUI
import XCTest

@testable import Macup

@MainActor
final class InstallationStoreTests: StubScriptCase {
    private func item(
        _ path: String, defaultPrefix: Bool = false, state: InstalledItem.State = .inactive
    ) -> InstalledItem {
        InstalledItem(
            manager: .npm, name: "example", version: "1.0.0",
            reference: .init(
                path: path + "/lib/node_modules/example", root: path, owner: "npm", isDefault: defaultPrefix,
                update: .init(executable: "/npm", arguments: ["update"], manualOnly: !defaultPrefix)),
            state: defaultPrefix ? .active : state, latest: "2.0.0")
    }

    func testLegacyIgnoresHistoryAndWaitPeriodMigrateOnlyToDefaultPrefix() throws {
        let store = store()
        let original = pkg("example")
        store.loadFixture(reports: [], packages: [original], log: "")
        settings.ignoredPackages = [original.id]
        store.history.add(ActionRecord(kind: .ignore, manager: .npm, package: "example", detail: "", succeeded: true))
        let oldDate = try XCTUnwrap(store.firstSeen[original.versionKey])
        let active = item("/home/current", defaultPrefix: true)
        let other = item("/usr/local")
        store.merge(
            ScanResult(packages: [active.package, other.package], installations: [active, other]), scanned: [.npm])
        XCTAssertEqual(settings.ignoredPackages, [active.package.id])
        XCTAssertEqual(store.firstSeen[active.package.versionKey], oldDate)
        XCTAssertEqual(store.history.records.first?.packageID, active.package.id)
        XCTAssertTrue(store.visible.isEmpty)
        XCTAssertEqual(store.pendingInstallationReviews, [other])
    }

    func testReviewCopiesAreSeparateFromUpdatesAndAutomaticBatches() {
        let store = store()
        let active = item("/current", defaultPrefix: true)
        let other = item("/usr/local")
        let onPath = item("/opt/homebrew", state: .active)
        store.loadFixture(
            reports: [], packages: [active.package, other.package, onPath.package], log: "",
            installations: [active, other, onPath])
        XCTAssertEqual(store.updatableCount, 1)
        XCTAssertEqual(store.visible.map(\.id), [active.package.id, onPath.package.id])
        XCTAssertEqual(store.unattendedUpdates.map(\.id), [active.package.id])
        XCTAssertEqual(store.pendingInstallationReviews, [other])
        XCTAssertEqual(CommandLineReport(store: store).ready.map(\.id), [active.package.id, onPath.package.id])
    }

    func testManagerBatchIsOnlyOfferedForUpdatesItCanRun() async {
        let store = store()
        let manual = [item("/usr/local", state: .active).package, item("/opt/homebrew", state: .active).package]
        store.loadFixture(reports: [], packages: manual, log: "")
        XCTAssertNil(store.batchUpdateTitle(for: .npm, items: store.eligible))
        XCTAssertEqual(store.individualUpdateCount, 2)

        store.loadFixture(reports: [], packages: manual + [pkg("lodash"), pkg("typescript")], log: "")
        XCTAssertEqual(store.batchUpdateTitle(for: .npm, items: store.eligible), "Update 2")
        await store.upgradeAll(.npm)

        XCTAssertEqual(Set(store.history.records.map(\.package)), ["lodash", "typescript"])
        XCTAssertTrue(store.history.records.allSatisfy(\.succeeded))
    }

    func testManualUpdatesLeaveUpdateAllDisabledAcrossReadyAndWaitingItems() async {
        var checkedSelf = false
        let store = store(installSource: .direct) { _ in checkedSelf = true }
        settings.minAgeHours = 24
        var reachable = item("/opt/homebrew", state: .active).package
        reachable.releaseDate = .distantPast
        var handoff = pkg("macOS", manager: .macos)
        handoff.releaseDate = Date()
        var cask = pkg("system-app", manager: .brew, kind: "cask")
        cask.extra = "admin"
        store.loadFixture(reports: [], packages: [reachable, handoff, cask], log: "")

        XCTAssertEqual(store.individualUpdates.map(\.id), [reachable.id, handoff.id, cask.id])
        XCTAssertEqual(store.individualUpdateCount, 3)
        XCTAssertTrue(store.batchUpdates.isEmpty)
        XCTAssertTrue(store.batchWaiting.isEmpty)
        XCTAssertEqual(store.updatableCount, 0)
        XCTAssertFalse(store.canUpdateAll)

        await store.upgradeAllEligible()
        XCTAssertTrue(store.history.records.isEmpty)
        XCTAssertFalse(checkedSelf)

        var waiting = pkg("jq", manager: .brew, kind: "formula")
        waiting.releaseDate = Date()
        let ready = pkg("ripgrep", manager: .cargo)
        store.loadFixture(reports: [], packages: [reachable, handoff, cask, waiting, ready], log: "")
        XCTAssertEqual(store.batchUpdates.map(\.id), [ready.id])
        XCTAssertEqual(store.batchWaiting.map(\.id), [waiting.id])
        XCTAssertTrue(store.canUpdateAll)
    }

    func testCombiningUpdateListsChangesDisplayOnly() async {
        let store = store()
        settings.minAgeHours = 24
        let batch = pkg("ripgrep", manager: .cargo)
        let active = item("/opt/homebrew", state: .active)
        let review = item("/usr/local")
        var manual = active.package
        manual.releaseDate = .distantPast
        var waitingHandoff = pkg("macOS", manager: .macos)
        waitingHandoff.releaseDate = Date()
        store.loadFixture(
            reports: [], packages: [batch, manual, waitingHandoff, review.package], log: "",
            installations: [active, review])

        XCTAssertEqual(store.primaryUpdateList.ready.map(\.id), [batch.id])
        XCTAssertEqual(store.primaryUpdateList.readyCount, 1)
        XCTAssertTrue(store.primaryUpdateList.waiting.isEmpty)

        settings.combineUpdateLists = true
        XCTAssertEqual(store.primaryUpdateList.ready.map(\.id), [batch.id, manual.id])
        XCTAssertEqual(store.primaryUpdateList.readyCount, 2)
        XCTAssertEqual(store.primaryUpdateList.waiting.map(\.id), [waitingHandoff.id])
        XCTAssertEqual(store.pendingInstallationReviews, [review])
        XCTAssertEqual(store.updatableCount, 1)
        XCTAssertEqual(store.unattendedUpdates.map(\.id), [batch.id])

        await store.upgradeAllEligible()
        XCTAssertEqual(store.history.records.map(\.package), [batch.name])
        XCTAssertTrue(store.history.records.allSatisfy(\.succeeded))
        XCTAssertEqual(store.primaryUpdateList.readyCount, 1)
        XCTAssertEqual(store.updatableCount, 0)

        settings.combineUpdateLists = false
        XCTAssertEqual(store.primaryUpdateList.readyCount, 0)
        XCTAssertTrue(store.primaryUpdateList.ready.isEmpty)
        XCTAssertTrue(store.primaryUpdateList.waiting.isEmpty)
        XCTAssertEqual(store.individualUpdates.map(\.id), [manual.id, waitingHandoff.id])
    }

    func testCachedNpmDowngradeIsDiscardedBeforeTheNextScan() {
        let store = UpdateStore(persist: true, directory: directory, installSource: .direct)
        var stale = item("/current", defaultPrefix: true)
        stale.version = "6.1.3"
        stale.latest = "5.20.1"
        store.loadFixture(reports: [], packages: [stale.package], log: "", installations: [stale])
        store.persist()

        let reloaded = UpdateStore(persist: true, directory: directory, installSource: .direct)
        XCTAssertTrue(reloaded.packages.isEmpty)
        XCTAssertTrue(reloaded.eligible.isEmpty)
        XCTAssertEqual(reloaded.installations, [stale])
    }

    func testInventoryPersistsAndOldStateWithoutInventoryStillLoads() throws {
        let store = UpdateStore(persist: true, directory: directory, installSource: .direct)
        let item = item("/current")
        store.loadFixture(reports: [], packages: [item.package], log: "", installations: [item])
        store.persist()
        let reloaded = UpdateStore(persist: true, directory: directory, installSource: .direct)
        XCTAssertEqual(reloaded.installations, [item])
        XCTAssertTrue(reloaded.visible.isEmpty, "Cached inventory must route the row before the next scan")
        XCTAssertEqual(reloaded.pendingInstallationReviews, [item])
        let file = directory.appendingPathComponent("state.json")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        object.removeValue(forKey: "installations")
        try JSONSerialization.data(withJSONObject: object).write(to: file)
        XCTAssertTrue(UpdateStore(persist: true, directory: directory, installSource: .direct).installations.isEmpty)
    }

    func testKeepIsScopedAndCanBeReversedWithoutIgnoringFutureUpdates() {
        let store = store()
        var other = item("/usr/local")
        let orphan = item("/opt/homebrew", state: .orphaned)
        store.loadFixture(
            reports: [], packages: [other.package, orphan.package], log: "", installations: [other, orphan])
        store.setInstallationKept(true, item: other)

        XCTAssertEqual(store.pendingInstallationReviews, [orphan])
        XCTAssertEqual(store.installations, [other, orphan])
        XCTAssertTrue(settings.ignoredPackages.isEmpty)
        XCTAssertTrue(store.visible.isEmpty)
        XCTAssertTrue(store.history.records.isEmpty)

        other.state = .active
        store.merge(
            ScanResult(packages: [other.package, orphan.package], installations: [other, orphan]), scanned: [.npm])
        XCTAssertEqual(store.visible.map(\.id), [other.package.id])

        other.state = .inactive
        store.merge(
            ScanResult(packages: [other.package, orphan.package], installations: [other, orphan]), scanned: [.npm])
        store.setInstallationKept(false, item: other)
        XCTAssertEqual(store.pendingInstallationReviews, [other, orphan])
    }

    func testInventorySearchReviewAndJSONExposeScopedIDsWithoutCommandsOrEnvironment() throws {
        var other = item("/usr/local")
        other.state = .orphaned
        other.reference.update?.environment = ["SECRET": "do-not-serialize"]
        let active = item("/current", defaultPrefix: true)
        XCTAssertEqual(InstallationList.filtered([other, active], query: "/usr"), [other])
        let report = InventoryReport(items: [other, active], checkedAt: Date())
        let json = report.json()
        XCTAssertTrue(json.contains("@installation="))
        XCTAssertFalse(json.contains("do-not-serialize"))
        XCTAssertTrue(report.text().contains("/usr/local/lib/node_modules/example"))
    }

    func testAmbiguousCLISelectionAndManagerMismatchFailBeforeRunning() async {
        let store = store(commandLine: true)
        let one = item("/one", defaultPrefix: true)
        let two = item("/two")
        store.loadFixture(reports: [], packages: [one.package, two.package], log: "", installations: [one, two])
        let ambiguous = await CommandLineTool.run(
            .init(command: .upgrade, now: true, dryRun: true, installationIDs: ["example"]), store: store)
        XCTAssertEqual(ambiguous, CommandLineTool.usageError)
        let mismatch = await CommandLineTool.run(
            .init(command: .upgrade, managers: [.dart], now: true, dryRun: true, installationIDs: [one.package.id]),
            store: store)
        XCTAssertEqual(mismatch, CommandLineTool.usageError)
        XCTAssertTrue(store.history.records.isEmpty)
    }

    func testIgnoreRejectsAmbiguousLegacyNamesAndUnignoreAcceptsScopedName() async {
        let store = store(commandLine: true)
        let one = item("/one", defaultPrefix: true)
        let two = item("/two")
        store.loadFixture(reports: [], packages: [one.package, two.package], log: "", installations: [one, two])
        let ambiguous = await CommandLineTool.run(.init(command: .ignore, names: ["npm:example"]), store: store)
        XCTAssertEqual(ambiguous, CommandLineTool.failed)
        XCTAssertTrue(settings.ignoredPackages.isEmpty)
        _ = await CommandLineTool.run(.init(command: .ignore, names: [one.package.id]), store: store)
        XCTAssertEqual(settings.ignoredPackages, [one.package.id])
        _ = await CommandLineTool.run(.init(command: .unignore, names: ["example"]), store: store)
        XCTAssertTrue(settings.ignoredPackages.isEmpty)
    }

    func testInventoryViewRendersDuplicatesAndUnknownVersions() throws {
        let store = store()
        var unknown = item("/usr/local")
        unknown.latest = nil
        unknown.note = "Could not check this prefix"
        store.loadFixture(
            reports: [], packages: [], log: "", installations: [item("/current", defaultPrefix: true), unknown])
        XCTAssertTrue(store.hasUncheckedInstallations)
        XCTAssertTrue(CommandLineReport(store: store).text().contains("No known updates"))
        let bitmap = try XCTUnwrap(renderBitmap(InstallationsView(scope: .constant(.review)).environment(store)))
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        if let output = ProcessInfo.processInfo.environment["MACUP_INSTALLATION_RENDER"] {
            try data.write(to: URL(fileURLWithPath: output))
        }
    }

    func testNewCLICommandsParseExactInstallationSelectors() {
        XCTAssertEqual(
            CommandLineRequest.parse(["macup", "inventory", "apps", "--json"]),
            .run(.init(command: .inventory, managers: [.apps], json: true)))
        XCTAssertEqual(
            CommandLineRequest.parse(["macup", "remove", "--installation=npm:example@installation=path", "--dry-run"]),
            .run(.init(command: .remove, dryRun: true, installationIDs: ["npm:example@installation=path"])))
        guard case .invalid = CommandLineRequest.parse(["macup", "remove"]) else {
            return XCTFail("Removal requires an exact selection")
        }
    }
}
