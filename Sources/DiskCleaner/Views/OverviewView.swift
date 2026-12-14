import SwiftUI
import AppKit

struct OverviewView: View {
    @Environment(AppState.self) private var app
    @Environment(OverviewModel.self) private var model
    @Environment(CleanupModel.self) private var cleanup
    @State private var hovered: String?
    @State private var confirmEmptyTrash = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.gap) {
                PageHeader(title: tr("Disk Overview"), subtitle: tr("See what takes up space and what you can reclaim."))
                HStack(alignment: .top, spacing: DS.gap) {
                    diskCard
                    VStack(spacing: DS.gap) {
                        reclaimTile
                        HStack(spacing: DS.gap) { trashTile; homeTile }
                    }
                    .frame(maxWidth: 460)
                }
                .fixedSize(horizontal: false, vertical: true)
                mapCard
            }
            .padding(.horizontal, 28).padding(.vertical, 22)
        }
        .scrollContentBackground(.hidden)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if model.scanning {
                    Button { model.cancel() } label: { Label(tr("Stop"), systemImage: "stop.fill") }
                } else {
                    Button { model.scanHome() } label: {
                        Label(model.root == nil ? tr("Analyze") : tr("Rescan"), systemImage: "arrow.clockwise")
                    }
                    .help(tr("Calculate disk usage in your home folder"))
                }
            }
        }
        .onAppear { app.refreshVolume() }
        .alert(tr("Empty the Trash?"), isPresented: $confirmEmptyTrash) {
            Button(tr("Empty Trash Permanently"), role: .destructive) { app.emptyTrash() }
            Button(tr("Cancel"), role: .cancel) {}
        } message: {
            Text(tr("This permanently deletes %@ of files in the Trash.", Fmt.bytes(app.trashSize ?? 0)))
        }
    }

    // MARK: Карточка диска

    private var diskCard: some View {
        HStack(spacing: 28) {
            if let v = app.volume {
                let frac = Double(v.used) / Double(max(v.total, 1))
                let usedColor: Color = frac > 0.9 ? .red : (frac > 0.8 ? .orange : .accentColor)
                ZStack {
                    RingGauge(fraction: frac, lineWidth: 20, color: usedColor)
                    VStack(spacing: 0) {
                        Text("\(Int((frac * 100).rounded()))%").font(.system(size: 30, weight: .bold, design: .rounded))
                            .contentTransition(.numericText()).animation(DS.spring, value: frac)
                        Text(tr("used")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 150, height: 150)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(tr("Disk is %@ percent full", Int(frac * 100)))

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "internaldrive.fill").foregroundStyle(.secondary)
                        Text(v.name).font(.headline)
                        Pill(text: v.fsType.uppercased())
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        BigNumber(text: Fmt.bytes(v.available), size: 40)
                        Text(tr("available of %@", Fmt.bytes(v.total))).foregroundStyle(.secondary)
                    }
                    Divider().opacity(0.5)
                    legendRow(color: usedColor, title: tr("Used"), value: Fmt.bytes(v.used))
                    legendRow(color: Color.primary.opacity(0.15), title: tr("Available"), value: Fmt.bytes(v.available))
                    if v.availableImportant > v.available + 1_000_000_000 {
                        Label(tr("macOS can reclaim %@ of purgeable space", Fmt.bytes(v.availableImportant - v.available)),
                              systemImage: "info.circle")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity)
        .card(padding: 24)
    }

    private func legendRow(color: Color, title: String, value: String) -> some View {
        HStack {
            Circle().fill(color).frame(width: 9, height: 9)
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit().fontWeight(.medium)
        }
        .font(.callout)
        .frame(maxWidth: 260)
    }

    // MARK: Плитки

    private var reclaimTile: some View {
        let scanning = cleanup.isScanning
        let top = cleanup.categories.filter { $0.scanned && $0.selectedSize > 0 }.sorted { $0.selectedSize > $1.selectedSize }.prefix(3)
        return Button { app.section = .cleanup } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    IconTile(symbol: "sparkles", color: .green, size: 30)
                    Text(tr("Safe to remove")).font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    BigNumber(text: Fmt.bytes(cleanup.selectedSize), size: 32).foregroundStyle(.green)
                    if scanning { ProgressView().controlSize(.small); Text(tr("Scanning")).font(.caption).foregroundStyle(.secondary) }
                }
                HStack(spacing: 6) {
                    ForEach(Array(top)) { c in
                        Pill(text: "\(c.def.title.components(separatedBy: " ").first ?? "") \(Fmt.bytes(c.selectedSize))", color: DS.color(for: c.id))
                    }
                }
                .animation(DS.spring, value: top.map(\.id))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .card(padding: 18)
        .hoverLift()
        .accessibilityHint(tr("Open Cleanup"))
    }

    private var trashTile: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                IconTile(symbol: "trash.fill", color: .gray, size: 28)
                Text(tr("Trash")).font(.headline)
            }
            if let t = app.trashSize {
                BigNumber(text: Fmt.bytes(t), size: 22)
                Button(tr("Empty…")) { confirmEmptyTrash = true }
                    .controlSize(.small).disabled(t == 0)
            } else {
                Text(tr("Full Disk Access is required")).font(.caption).foregroundStyle(.secondary)
                Button(tr("Open Settings")) {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                }
                .controlSize(.small)
            }
        }
        .card(padding: 16)
    }

    private var homeTile: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                IconTile(symbol: "house.fill", color: .blue, size: 28)
                Text(tr("Home Folder")).font(.headline)
            }
            if let r = model.root {
                BigNumber(text: Fmt.bytes(r.size), size: 22)
                Text(tr("Files: %@", r.fileCount.formatted())).font(.caption).foregroundStyle(.secondary)
            } else if model.scanning {
                BigNumber(text: Fmt.bytes(model.progressBytes), size: 22)
                Text(tr("Calculating…")).font(.caption).foregroundStyle(.secondary)
            } else {
                Shimmer(width: 90, height: 18)
                Text(tr("Ready to analyze")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .card(padding: 16)
    }

    // MARK: Карта

    private var mapCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text(tr("Home Folder Map")).font(.title3.weight(.semibold))
                Spacer()
                if let c = model.current, !model.scanning {
                    Text(tr("%1$@ · Files: %2$@", Fmt.bytes(c.size), c.fileCount.formatted())).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if model.scanning {
                scanningState
            } else if let cur = model.current {
                breadcrumbs
                HStack(alignment: .top, spacing: DS.gap) {
                    TreemapView(node: cur, onOpen: { model.open($0) }, menu: { AnyView(menu(for: $0)) }, hovered: $hovered)
                        .id(cur.id)
                        .transition(.asymmetric(insertion: .scale(scale: 0.96).combined(with: .opacity), removal: .opacity))
                        .frame(minWidth: 420, minHeight: 440)
                    childList(cur).frame(width: 330)
                }
                .animation(DS.spring, value: cur.id)
            } else {
                emptyState
            }
        }
        .card(padding: 20)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.grid.3x3.square").font(.system(size: 52, weight: .light)).foregroundStyle(.tint)
                .symbolEffect(.pulse, options: .repeating)
            Text(tr("Find out what takes up space")).font(.title3.weight(.semibold))
            Text(tr("The scan reads file sizes and usually takes a couple of minutes."))
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button { model.scanHome() } label: {
                Label(tr("Analyze Home Folder"), systemImage: "magnifyingglass").padding(.horizontal, 6)
            }
            .prominentGlassButton().controlSize(.large)
        }
        .frame(maxWidth: .infinity, minHeight: 360)
    }

    private var scanningState: some View {
        VStack(spacing: 16) {
            ProgressView().controlSize(.large)
            BigNumber(text: Fmt.bytes(model.progressBytes), size: 30)
            Text(model.progressText).font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).frame(maxWidth: 520)
            Button(tr("Stop")) { model.cancel() }.glassButton()
        }
        .frame(maxWidth: .infinity, minHeight: 360)
    }

    private var breadcrumbs: some View {
        HStack(spacing: 2) {
            Button { withAnimation(DS.spring) { model.up() } } label: {
                Image(systemName: "chevron.left").frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .disabled(model.current === model.root)
            .help(tr("Back"))
            ForEach(model.path, id: \.id) { n in
                Button { withAnimation(DS.spring) { model.open(n) } } label: {
                    HStack(spacing: 4) {
                        if n === model.root { Image(systemName: "house.fill") }
                        Text(n === model.root ? tr("Go Home") : n.name)
                    }
                    .fontWeight(n === model.current ? .semibold : .regular)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(n === model.current ? Color.primary.opacity(0.10) : .clear, in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(n === model.current ? Color.primary : .secondary)
                if n !== model.current { Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary) }
            }
        }
        .font(.callout.weight(.medium))
        .padding(.horizontal, 8).padding(.vertical, 4)
        .glassCapsule()
    }

    private func childList(_ cur: SizeNode) -> some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(cur.children.prefix(200), id: \.id) { c in
                    ChildRow(node: c, parentSize: cur.size, highlighted: hovered == c.url.path)
                        .onTapGesture(count: 2) { withAnimation(DS.spring) { model.open(c) } }
                        .onHover { h in hovered = h ? c.url.path : nil }
                        .contextMenu { menu(for: c) }
                }
            }
        }
        .frame(maxHeight: 440)
    }

    @ViewBuilder
    private func menu(for n: SizeNode) -> some View {
        if n.isDir { Button(tr("Open")) { model.open(n) } }
        Button(tr("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([n.url]) }
        Divider()
        Button(tr("Move to an External Drive…")) {
            app.migrationSource = n.url
            app.section = .migrate
        }
        let verdict = SafetyGuard.check(n.url, scope: [.userContent])
        Button(verdict == .ok ? tr("Delete…") : tr("Cannot delete: %@", verdict.reason ?? ""), role: .destructive) {
            let item = CleanItem(id: n.url.path, title: n.name, detail: n.url.tildePath, size: n.size,
                                 action: .files([n.url]), scope: [.userContent], date: n.url.modificationDate)
            app.deletion = DeletionRequest(title: tr("Remove Selected Item"), items: [item]) { results in
                model.removed(urls: results.filter { $0.ok }.flatMap { $0.item.urls })
                app.refreshVolume()
            }
        }
        .disabled(verdict != .ok)
    }
}

private struct ChildRow: View {
    let node: SizeNode
    let parentSize: Int64
    let highlighted: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: node.url.path)).resizable().frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(node.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(Fmt.bytes(node.size)).monospacedDigit().foregroundStyle(.secondary)
                }
                CapacityBar(fraction: Double(node.size) / Double(max(parentSize, 1)), height: 4)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(highlighted ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
        .animation(DS.snappy, value: highlighted)
        .help(node.isDir ? tr("Double-click to open") : node.url.tildePath)
    }
}
