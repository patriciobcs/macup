import SwiftUI

/// The list of pending updates shown in the main window.
struct UpdatesView: View {
    @Environment(UpdateStore.self) private var store
    @Binding var scope: Scope

    enum Scope { case updates, manual }

    init(scope: Binding<Scope> = .constant(.updates)) {
        _scope = scope
    }

    private var showsManualList: Bool { scope == .manual && !store.settings.combineUpdateLists }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .font(.body)
    }

    // MARK: Header

    private var header: some View {
        HStack {
            if store.settings.combineUpdateLists {
                Text("Updates").fontWeight(.semibold)
            } else {
                Picker("Updates to show", selection: $scope) {
                    Text(store.updatableCount > 0 ? "Updates (\(store.updatableCount))" : "Updates").tag(Scope.updates)
                    Text(store.manualUpdatesTitle).tag(Scope.manual)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            Spacer()
            if store.isScanning {
                ProgressView().controlSize(.small)
            } else {
                Button {
                    Task { await store.scan() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless).help("Check now").accessibilityLabel("Check now")
            }
        }
        .padding(.horizontal, 12).frame(height: 44)  // same height as the output pane's header so the dividers line up
    }

    // MARK: Body

    @ViewBuilder private var content: some View {
        let primary = store.primaryUpdateList
        let individual = showsManualList ? store.individualUpdates : []
        let eligible = showsManualList ? individual.filter { store.isEligible($0) } : primary.ready
        let waiting = showsManualList ? individual.filter { !store.isEligible($0) } : primary.waiting
        let selfUpdate = showsManualList ? store.individualSelfUpdate : primary.selfUpdate
        if eligible.isEmpty && waiting.isEmpty && selfUpdate == nil
            && (showsManualList || !store.hasScanProblems)
        {
            emptyState
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let selfUpdate { PackageRow(pkg: selfUpdate, eligible: true) }
                    ForEach(Manager.allCases) { manager in
                        let items = eligible.filter { $0.manager == manager }
                        if !items.isEmpty { section(manager, items: items) }
                    }
                    if !waiting.isEmpty { waitingSection(waiting) }
                    if !showsManualList && store.hasScanProblems {
                        if eligible.isEmpty && waiting.isEmpty && selfUpdate == nil {
                            Text("Could not check all updates").fontWeight(.semibold)
                                .padding(.horizontal, 12).padding(.top, 8)
                        }
                        if let err = store.scanError {
                            Label(err, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout)
                                .padding(12)
                        }
                        if store.isOffline { OfflineRow() }
                        ForEach(store.problems) { ProblemRow(report: $0) }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private var emptyState: some View {
        Text(emptyMessage)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 120, maxHeight: .infinity)
    }

    private var emptyMessage: String {
        if store.isScanning { return "Checking for updates…" }
        if showsManualList { return "No manual updates." }
        if store.individualUpdateCount > 0 || !store.waiting.isEmpty {
            return "No updates ready for Update All."
        }
        if store.hasUncheckedInstallations { return "No known updates." }
        return "Everything is up to date."
    }

    private func section(_ manager: Manager, items: [OutdatedPackage]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("\(manager.title) · \(items.count)", systemImage: manager.symbol)
                    .fontWeight(.semibold).foregroundStyle(.secondary)
                if store.needsAdmin(manager) {
                    Label("Asks for your password", systemImage: "lock").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if let title = store.batchUpdateTitle(for: manager, items: items) {
                    Button(title) { Task { await store.upgradeAll(manager) } }
                        .disabled(store.isUpgrading(manager) || store.isUpgradingAnything)
                }
            }
            .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 2)
            ForEach(items) { PackageRow(pkg: $0, eligible: true) }
        }
    }

    private func waitingSection(_ items: [OutdatedPackage]) -> some View {
        DisclosureGroup {
            ForEach(items) { PackageRow(pkg: $0, eligible: false) }
        } label: {
            Text("\(items.count) newer release\(items.count == 1 ? "" : "s") waiting for the minimum age")
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12).padding(.top, 8)
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            if let last = store.lastScan {
                Text("Checked \(last, format: .relative(presentation: .named))").font(.callout).foregroundStyle(
                    .secondary)
            }
            Spacer()
            if !showsManualList {
                Button(store.updatableCount > 0 ? "Update All (\(store.updatableCount))" : "Update All") {
                    Task { await store.upgradeAllEligible() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!store.canUpdateAll).help(store.updateAllHelp)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}

struct PackageRow: View {
    @Environment(UpdateStore.self) private var store
    let pkg: OutdatedPackage
    let eligible: Bool
    private var allowsRemoval: Bool { pkg.supportsRemoval && !UpdateStore.isSelfCask(pkg) }

    var body: some View {
        row.contextMenu {
            if !UpdateStore.isSelfCask(pkg) {
                Button("Ignore \(pkg.name)") { store.ignore(pkg) }
            }
            if allowsRemoval {
                Button("Remove \(pkg.name)…") { confirmAndRemove() }
            }
            if store.updatesInTerminal(pkg) {
                Button("Copy Update Command") { Task { await store.copyUpdateCommand(pkg) } }
            }
            if let failure = store.failure(for: pkg) {
                Button("Copy Error") {
                    Support.copy(
                        Support.details(
                            title: "Update of \(pkg.name) failed", manager: pkg.manager, raw: failure,
                            version: store.version(of: pkg.manager)))
                }
                Button("Report on GitHub…") {
                    NSWorkspace.shared.open(
                        Support.issueURL(
                            title: "\(pkg.manager.title): update of \(pkg.name) failed",
                            body: Support.details(
                                title: "Update of \(pkg.name) failed", manager: pkg.manager, raw: failure,
                                version: store.version(of: pkg.manager))))
                }
            }
        }
    }

    private var row: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(pkg.name).fontWeight(.semibold).lineLimit(1)
                    if pkg.isSecurity {
                        Label("Security", systemImage: "exclamationmark.shield.fill")
                            .font(.callout.weight(.semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.red, in: Capsule())
                            .help(pkg.advisories.joined(separator: ", "))
                    }
                }
                if let installation = pkg.installation {
                    Text("\(installation.owner) · \(installation.path)")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .help(installation.path)
                }
                if let reason = store.individualUpdateReason(pkg) {
                    Text(reason).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                } else if store.settings.combineUpdateLists && !store.canBatchUpdate(pkg) {
                    Text("Manual update").font(.callout).foregroundStyle(.secondary)
                }
                // Longest phrasing that fits the available width: sentences → short words → icons.
                ViewThatFits(in: .horizontal) {
                    detailLine(style: .full)
                    detailLine(style: .short)
                    detailLine(style: .icons)
                }
                .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                .help(DateText.tooltip(for: pkg, referenceDate: store.referenceDate(of: pkg)))
                if let failure = store.failure(for: pkg) {
                    Text(failure.split(separator: "\n").first.map(String.init) ?? failure)
                        .font(.callout).foregroundStyle(.red).lineLimit(2)
                }
            }
            Spacer()
            if store.isUpgrading(pkg) {
                ProgressView().controlSize(.small)
            } else if store.updatesInTerminal(pkg) {
                Button("Update in Terminal") { Task { await store.upgrade(pkg) } }
                    .help(store.terminalUpdateHelp(pkg))
            } else if let failure = store.failure(for: pkg) {
                Button {
                    store.reveal(pkg)
                } label: {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
                }
                .buttonStyle(.borderless).help("Update failed:\n\(failure)\n\nClick to show the output.")
                .accessibilityLabel("Update failed, show output")
                Button("Retry") { Task { await store.upgrade(pkg) } }
            } else {
                Button(pkg.updateButtonTitle) { Task { await store.upgrade(pkg) } }
                    .help(
                        pkg.opensExternally
                            ? pkg.updateHelp
                            : eligible ? "Update \(pkg.name)" : "Update now, before the minimum age has passed")
            }
            IgnoreUpdateButton(pkg: pkg)
            if allowsRemoval && !store.isUpgrading(pkg) {
                Button {
                    confirmAndRemove()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless).foregroundStyle(.secondary).help("Remove \(pkg.name)")
                .accessibilityLabel("Remove \(pkg.name)")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
        .opacity(eligible ? 1 : 0.6)
    }

    private func confirmAndRemove() {
        if UpdateStore.confirmRemoval(of: pkg) { Task { await store.remove(pkg) } }
    }

    private enum DetailStyle { case full, short, icons }

    @ViewBuilder private func detailLine(style: DetailStyle) -> some View {
        let ref = store.referenceDate(of: pkg)
        HStack(spacing: 4) {
            Text("\(pkg.installed) → \(pkg.latest)").monospacedDigit().layoutPriority(1)
            Text("·")
            switch style {
            case .full:
                Text(ageText(ref, long: true))
                if let up = pkg.updatedAt {
                    Text("·")
                    Text("last updated \(up, format: .relative(presentation: .named))")
                }
            case .short:
                Text(ageText(ref, long: false))
                if let up = pkg.updatedAt {
                    Text("·")
                    Text("updated \(DateText.short(Date().timeIntervalSince(up)))")
                }
            case .icons:
                Label(ref.map { DateText.short(Date().timeIntervalSince($0)) } ?? "new", systemImage: releaseSymbol)
                if let up = pkg.updatedAt {
                    Text("·")
                    Label(DateText.short(Date().timeIntervalSince(up)), systemImage: "clock.arrow.circlepath")
                }
            }
            if pkg.isSystem {
                Text("·")
                if style == .icons { Image(systemName: "lock") } else { Label("macOS", systemImage: "lock") }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var releaseSymbol: String {
        switch pkg.dateSource {
        case .registry, .homebrew: "sparkles"
        case .firstSeen: "eye"
        }
    }

    private func ageText(_ ref: Date?, long: Bool) -> String {
        guard let ref else { return long ? "just found" : "new" }
        let rel =
            long
            ? ref.formatted(.relative(presentation: .named)) : "\(DateText.short(Date().timeIntervalSince(ref))) ago"
        switch pkg.dateSource {
        case .registry: return "released \(rel)"
        case .homebrew: return "bumped \(rel)"
        case .firstSeen: return long ? "first seen \(rel)" : "seen \(rel)"
        }
    }
}

/// Ignore is reversible and does not remove the installed copy.
struct IgnoreUpdateButton: View {
    @Environment(UpdateStore.self) private var store
    let pkg: OutdatedPackage
    var compact = false

    var body: some View {
        if !UpdateStore.isSelfCask(pkg) && !store.isUpgrading(pkg) {
            Button {
                store.ignore(pkg)
            } label: {
                if compact {
                    Image(systemName: "eye.slash").font(.body)
                } else {
                    Text("Ignore")
                }
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Hide updates for \(pkg.name). Restore them in Settings under Ignored packages.")
            .accessibilityLabel("Ignore \(pkg.name)")
        }
    }
}
