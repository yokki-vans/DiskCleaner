import SwiftUI
import AppKit
import Observation

@MainActor @Observable
final class UninstallModel {
    var apps: [InstalledApp] = []
    var loading = false
    var search = ""
    var selectedID: String?
    var leftovers: [CleanItem] = []
    var leftoverSelected: Set<String> = []
    var findingLeftovers = false

    var filtered: [InstalledApp] {
        search.isEmpty ? apps : apps.filter { $0.name.localizedCaseInsensitiveContains(search) || $0.bundleID.localizedCaseInsensitiveContains(search) }
    }
    var selected: InstalledApp? { apps.first { $0.id == selectedID } }

    func load() {
        guard !loading else { return }
        loading = true
        Task.detached(priority: .userInitiated) {
            let list = Uninstaller.listApps()
            await MainActor.run { self.apps = list; self.loading = false }
            // Размеры — в фоне, параллельно
            let sizes = UnsafeMutableBufferPointer<Int64>.allocate(capacity: list.count)
            DispatchQueue.concurrentPerform(iterations: list.count) { i in sizes[i] = DirScanner.size(of: list[i].url) }
            let arr = Array(sizes); sizes.deallocate()
            await MainActor.run {
                for (i, a) in list.enumerated() {
                    if let idx = self.apps.firstIndex(of: a) { self.apps[idx].size = arr[i] }
                }
            }
        }
    }

    func select(_ id: String?) {
        selectedID = id
        leftovers = []
        guard let app = selected else { return }
        findingLeftovers = true
        Task.detached {
            let l = Uninstaller.leftovers(for: app)
            await MainActor.run {
                guard self.selectedID == app.id else { return }
                self.leftovers = l
                self.leftoverSelected = Set(l.map { $0.id })
                self.findingLeftovers = false
            }
        }
    }

    func removedApp(_ results: [CleanResult]) {
        let gone = Set(results.filter { $0.ok }.map { $0.item.id })
        apps.removeAll { gone.contains($0.id) }
        leftovers.removeAll { gone.contains($0.id) }
        if let s = selectedID, gone.contains(s) { selectedID = nil }
    }
}

struct UninstallView: View {
    @Environment(AppState.self) private var app
    @Environment(UninstallModel.self) private var model
    @AppStorage("uiMode") private var mode: UIMode = .simple
    @State private var hoveredApp: String?

    var body: some View {
        @Bindable var model = model
        HStack(alignment: .top, spacing: DS.gap) {
            appList.frame(width: 340)
            detail.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 28).padding(.vertical, 22)
        .searchable(text: $model.search, placement: .toolbar, prompt: tr("Search Apps"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { model.apps = []; model.load() } label: { Label(tr("Refresh"), systemImage: "arrow.clockwise") }
                    .help(tr("Refresh the app list"))
            }
        }
        .onAppear { if model.apps.isEmpty { model.load() } }
    }

    private var appList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(mode == .simple ? tr("Apps") : tr("Applications")).font(.title3.weight(.semibold))
                Spacer()
                Text("\(model.filtered.count)").foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.horizontal, 6)
            ScrollView {
                LazyVStack(spacing: 2) {
                    if model.loading && model.apps.isEmpty {
                        ForEach(0..<8, id: \.self) { _ in
                            HStack { Shimmer(width: 32, height: 32); Shimmer(width: 160, height: 14); Spacer() }.padding(8)
                        }
                    }
                    ForEach(model.filtered) { a in appRow(a) }
                }
            }
        }
        .card(padding: 14)
    }

    private func appRow(_ a: InstalledApp) -> some View {
        let selected = model.selectedID == a.id
        return Button { withAnimation(DS.snappy) { model.select(a.id) } } label: {
            HStack(spacing: 10) {
                Image(nsImage: a.icon).resizable().frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(a.name).lineLimit(1).fontWeight(selected ? .semibold : .regular)
                    Text(a.version).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if a.size > 0 {
                    Text(Fmt.bytes(a.size)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                } else {
                    Shimmer(width: 44, height: 10)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(selected ? Color.accentColor.opacity(0.16) : (hoveredApp == a.id ? Color.primary.opacity(0.05) : .clear),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in hoveredApp = h ? a.id : nil }
        .animation(DS.snappy, value: hoveredApp)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var detail: some View {
        if let a = model.selected {
            let leftoverSize = model.leftovers.filter { model.leftoverSelected.contains($0.id) }.reduce(Int64(0)) { $0 + $1.size }
            VStack(alignment: .leading, spacing: DS.gap) {
                HStack(spacing: 18) {
                    Image(nsImage: a.icon).resizable().frame(width: 88, height: 88)
                        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(a.name).font(.system(size: 28, weight: .bold))
                        HStack(spacing: 6) {
                            if !a.version.isEmpty { Pill(text: tr("Version %@", a.version)) }
                            if a.fromAppStore { Pill(text: "App Store", color: .blue) }
                            if RunningApps.isRunning(bundleID: a.bundleID) { Pill(text: tr("Running"), color: .orange) }
                        }
                        if mode == .pro {
                            Text(a.bundleID).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        } else if let used = a.lastUsed {
                            Text(tr("Last opened: %@", Fmt.date.string(from: used))).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(tr("Recoverable space")).font(.callout).foregroundStyle(.secondary)
                        BigNumber(text: Fmt.bytes(a.size + leftoverSize), size: 30)
                    }
                }
                .card(padding: 22)

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(mode == .simple ? tr("App Settings & Temporary Files") : tr("Leftover Files in ~/Library")).font(.title3.weight(.semibold))
                        Spacer()
                        if !model.leftovers.isEmpty { Text(Fmt.bytes(leftoverSize)).foregroundStyle(.secondary).monospacedDigit() }
                    }
                    if model.findingLeftovers {
                        HStack { ProgressView().controlSize(.small); Text(tr("Looking for settings, caches, and containers…")).foregroundStyle(.secondary) }
                    } else if model.leftovers.isEmpty {
                        Label(tr("No leftover files found in ~/Library"), systemImage: "checkmark.seal")
                            .foregroundStyle(.secondary)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(model.leftovers) { item in leftoverRow(item) }
                            }
                        }
                    }
                }
                .card(padding: 20)
                .frame(maxHeight: .infinity, alignment: .top)

                HStack(spacing: 12) {
                    Spacer()
                    if mode == .pro {
                        Button(tr("Remove Leftover Files…")) { request(app: a, includeApp: false) }
                            .glassButton().controlSize(.large)
                            .disabled(model.leftoverSelected.isEmpty)
                    }
                    Button { request(app: a, includeApp: true) } label: {
                        Label(tr("Uninstall App…"), systemImage: "trash")
                    }
                    .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
                }
            }
            .id(a.id)
            .transition(.opacity.combined(with: .move(edge: .trailing)))
        } else {
            VStack(spacing: 14) {
                Image(systemName: "app.dashed").font(.system(size: 56, weight: .light)).foregroundStyle(.tint)
                Text(tr("Select an app")).font(.title3.weight(.semibold))
                Text(tr("Review its settings, caches, and containers in ~/Library.\nThe list shows third-party apps."))
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .card(padding: 30)
        }
    }

    private func leftoverRow(_ item: CleanItem) -> some View {
        let isOn = Binding(get: { model.leftoverSelected.contains(item.id) },
                           set: { on in if on { model.leftoverSelected.insert(item.id) } else { model.leftoverSelected.remove(item.id) } })
        return HStack(spacing: 10) {
            Toggle("", isOn: isOn).labelsHidden().accessibilityLabel(item.title)
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.urls.first?.path ?? "")).resizable().frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(item.title).lineLimit(1)
                    if let t = item.tag { Pill(text: t, color: .orange) }
                }
                Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if item.sizeUnknown {
                Label(tr("Access restricted"), systemImage: "lock").font(.caption).foregroundStyle(.secondary)
                    .help(tr("macOS restricts reading this folder. Use Full Disk Access to calculate its size."))
            } else {
                Text(Fmt.bytes(item.size)).monospacedDigit()
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(DS.snappy) { isOn.wrappedValue.toggle() } }
    }

    private func request(app a: InstalledApp, includeApp: Bool) {
        var items = model.leftovers.filter { model.leftoverSelected.contains($0.id) }
        if includeApp { items.insert(Uninstaller.appItem(a), at: 0) }
        app.deletion = DeletionRequest(title: includeApp ? tr("Uninstall %@", a.name) : tr("Leftover Files for %@", a.name), items: items) { results in
            model.removedApp(results)
            app.refreshVolume()
        }
    }
}
