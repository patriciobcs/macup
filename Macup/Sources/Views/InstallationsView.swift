import AppKit
import SwiftUI

struct InstallationsView: View {
    @Environment(UpdateStore.self) private var store
    @Binding var scope: Scope
    @State private var query = ""

    enum Scope { case all, review }

    private var items: [InstalledItem] {
        InstallationList.filtered(
            scope == .review ? store.pendingInstallationReviews : store.installations, query: query)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Show", selection: $scope) {
                    Text("All Installations").tag(Scope.all)
                    Text(store.reviewCopiesTitle).tag(Scope.review)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                TextField("Search apps, tools, owners or paths", text: $query).textFieldStyle(.roundedBorder)
                Button("Check Now") { Task { await store.scan() } }.disabled(store.isScanning)
            }.padding()
            if scope == .review {
                Text(
                    "Your shell doesn’t select these npm copies. Keep a copy to clear it from review "
                        + "or remove it if you no longer use it."
                )
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal).padding(.bottom, 10)
            }
            Divider()
            if items.isEmpty {
                ContentUnavailableView(
                    emptyTitle,
                    systemImage: "square.stack.3d.up",
                    description: scope == .all && query.isEmpty
                        ? Text("Check now to discover installed apps, runtimes and command-line tools.") : nil)
            } else {
                List(items) { item in InstallationRow(item: item, reviewing: scope == .review) }
                    .listStyle(.inset)
            }
        }
        .font(.body)
        .frame(minWidth: 780, idealWidth: 900, minHeight: 480, idealHeight: 620)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var emptyTitle: String {
        if store.isScanning { return "Checking installations…" }
        if scope == .review && query.isEmpty { return "No installations to review" }
        return "No matching installations"
    }
}

enum InstallationList {
    static func filtered(_ items: [InstalledItem], query: String) -> [InstalledItem] {
        items.filter { item in
            query.isEmpty
                || [item.name, item.reference.path, item.reference.owner, item.note]
                    .contains { $0.localizedCaseInsensitiveContains(query) }
        }.sorted {
            if $0.name != $1.name { return $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return $0.reference.path < $1.reference.path
        }
    }
}

private struct InstallationRow: View {
    @Environment(UpdateStore.self) private var store
    let item: InstalledItem
    let reviewing: Bool

    private var kept: Bool { store.settings.keptInstallations.contains(item.id) }

    private var canAct: Bool {
        guard !reviewing, let action = item.reference.update else { return false }
        return action.isHandoff || item.latest == nil || item.updateAvailable == true
            || item.latest.map { Version.isNewer($0, than: item.version) } == true
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: item.manager.symbol).frame(width: 20).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(item.name).fontWeight(.semibold)
                    Text(item.version).foregroundStyle(.secondary)
                    if !reviewing, let latest = item.latest,
                        item.updateAvailable == true || Version.isNewer(latest, than: item.version)
                    {
                        Text("→ \(latest)").foregroundStyle(.secondary)
                    }
                    Text(item.requiresReview && kept ? "Kept" : item.state.rawValue.capitalized)
                        .font(.callout).foregroundStyle(.secondary)
                }
                Text(item.reference.path).font(.callout.monospaced()).textSelection(.enabled)
                    .lineLimit(2).truncationMode(.middle)
                Text(item.note.isEmpty ? "Managed by \(item.reference.owner)" : item.note)
                    .font(.callout).foregroundStyle(.secondary)
                if !reviewing && item.latest == nil && item.state != .managed {
                    Text("Latest version unknown").font(.callout).foregroundStyle(.secondary)
                }
                if let failure = store.failure(for: item.package) {
                    Text(failure).font(.callout).foregroundStyle(.red).lineLimit(2)
                }
            }
            Spacer()
            if store.isUpgrading(item.package) {
                ProgressView().controlSize(.small)
            } else if canAct, let action = item.reference.update {
                Button(action.title) { Task { await store.upgrade(item.package) } }
                    .disabled(store.isUpgradingAnything)
                    .help(
                        item.requiresReview
                            ? "Updating this copy may restore its command links." : item.package.updateHelp)
            }
            if item.requiresReview {
                Button(kept ? "Review Again" : "Keep") { store.setInstallationKept(!kept, item: item) }
                    .disabled(store.isUpgrading(item.package))
            }
            if item.reference.remove != nil {
                Button("Remove…") {
                    if UpdateStore.confirmRemoval(of: item.package) { Task { await store.remove(item.package) } }
                }.disabled(store.isUpgradingAnything)
            }
        }
        .padding(.vertical, 5)
        .contextMenu {
            Button("Copy Path") { Support.copy(item.reference.path) }
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.reference.path)])
            }
            if !reviewing, let action = item.reference.update, action.kind != .nodePatch {
                Button("Copy Update Command") { Support.copy(InstallationActions.commandLine(action)) }
            }
        }
    }
}
