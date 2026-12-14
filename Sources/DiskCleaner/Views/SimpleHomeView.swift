import SwiftUI
import AppKit

/// Простой режим: один экран, одна кнопка, понятные слова. Чистит только то, что программы пересоздадут сами,
/// и только в Корзину. Всё остальное — в режиме Pro.
struct SimpleHomeView: View {
    @Environment(AppState.self) private var app
    @Environment(CleanupModel.self) private var model
    @AppStorage("uiMode") private var mode: UIMode = .simple
    @State private var confirmTrash = false

    /// Понятные названия категорий для неспециалиста.
    private static let friendly: [String: (title: String, text: String, icon: String)] = [
        "caches": (tr("Temporary App Files"), tr("Apps recreate these files when needed"), "archivebox.fill"),
        "logs": (tr("Logs & Error Reports"), tr("Used for diagnostics"), "doc.text.fill"),
        "browsers": (tr("Browser Cache"), tr("Keeps passwords, bookmarks, and history"), "globe"),
        "dev": (tr("Developer Build Files"), tr("Temporary build files"), "hammer.fill"),
        "ai": (tr("Temporary AI Assistant Files"), tr("Drafts and temporary folders"), "sparkles"),
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                hero
                actionArea
                groups
                hints
            }
            .frame(maxWidth: 860)
            .padding(.horizontal, 28).padding(.vertical, 26)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
        .onAppear { app.refreshVolume() }
        .alert(tr("Empty the Trash?"), isPresented: $confirmTrash) {
            Button(tr("Empty Trash"), role: .destructive) {
                app.emptyTrash()
                withAnimation(DS.spring) { app.lastSimpleFreed = nil }
            }
            Button(tr("Cancel"), role: .cancel) {}
        } message: {
            Text(tr("Emptying the Trash deletes its contents permanently."))
        }
    }

    // MARK: Состояние диска

    private var hero: some View {
        let v = app.volume
        let freeFrac = v.map { Double($0.available) / Double(max($0.total, 1)) } ?? 1
        let status: (String, Color, String) =
            freeFrac < 0.10 ? (tr("Your disk is almost full"), .red, "exclamationmark.triangle.fill") :
            freeFrac < 0.20 ? (tr("Free space is running low"), .orange, "exclamationmark.circle.fill") :
                              (tr("You have room on your disk"), .green, "checkmark.circle.fill")
        return VStack(spacing: 16) {
            Label(status.0, systemImage: status.2)
                .font(.title2.weight(.semibold))
                .foregroundStyle(status.1)
                .symbolRenderingMode(.hierarchical)
            ZStack {
                RingGauge(fraction: 1 - freeFrac, lineWidth: 22, color: status.1 == .green ? .accentColor : status.1)
                VStack(spacing: 2) {
                    BigNumber(text: v.map { Fmt.bytes($0.available) } ?? "—", size: 40)
                    Text(tr("available")).foregroundStyle(.secondary)
                }
            }
            .frame(width: 230, height: 230)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tr("%1$@ available of %2$@", v.map { Fmt.bytes($0.available) } ?? "", v.map { Fmt.bytes($0.total) } ?? ""))
            if let v { Text(tr("of %1$@ on %2$@", Fmt.bytes(v.total), v.name)).foregroundStyle(.secondary) }
        }
        .padding(.top, 6)
    }

    // MARK: Главная кнопка

    @ViewBuilder
    private var actionArea: some View {
        Group {
            if let freed = app.lastSimpleFreed {
                doneCard(freed)
            } else if model.isScanning && model.simpleSize == 0 {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.large)
                    Text(tr("Looking for temporary files…")).font(.title3).foregroundStyle(.secondary)
                }
                .frame(height: 120)
            } else if model.simpleSize > 0 {
                VStack(spacing: 12) {
                    Button { clean() } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "sparkles")
                            Text(tr("Free Up %@", Fmt.bytes(model.simpleSize)))
                                .contentTransition(.numericText())
                        }
                        .font(.title2.weight(.semibold))
                        .padding(.horizontal, 26).padding(.vertical, 10)
                    }
                    .prominentGlassButton()
                    .controlSize(.extraLarge)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isScanning)
                    .animation(DS.spring, value: model.simpleSize)
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.shield.fill").foregroundStyle(.green)
                        Text(model.isScanning ? tr("Still scanning. The total may increase.") :
                                tr("Temporary files go to the Trash, where you can restore them."))
                    }
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                }
            } else {
                Label(tr("No temporary files to clean up"), systemImage: "checkmark.seal.fill")
                    .font(.title3).foregroundStyle(.green)
                    .frame(height: 80)
            }
        }
        .transition(.scale(scale: 0.95).combined(with: .opacity))
        .animation(DS.spring, value: app.lastSimpleFreed)
    }

    private func doneCard(_ freed: Int64) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 56)).foregroundStyle(.green)
                .symbolEffect(.bounce, value: freed)
            Text(tr("Moved %@ to the Trash", Fmt.bytes(freed))).font(.title2.weight(.semibold))
            Text(tr("Empty the Trash to free up this space.")).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button(tr("Later")) { withAnimation(DS.spring) { app.lastSimpleFreed = nil } }
                    .glassButton().controlSize(.large)
                Button { confirmTrash = true } label: { Label(tr("Empty Trash…"), systemImage: "trash") }
                    .prominentGlassButton().controlSize(.large)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .glassSurface(tint: .green)
    }

    // MARK: Что будет удалено

    private var groups: some View {
        let cats = model.simpleCategoryStates.filter { !$0.scanned || $0.scanning || model.simpleItems($0).reduce(0, { $0 + $1.size }) > 0 }
        return VStack(alignment: .leading, spacing: 10) {
            if !cats.isEmpty {
                Text(tr("What Will Be Removed")).font(.headline).foregroundStyle(.secondary).padding(.leading, 4)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
                ForEach(cats) { c in
                    let f = Self.friendly[c.id] ?? (c.def.title, c.def.summary, c.def.icon)
                    let size = model.simpleItems(c).reduce(Int64(0)) { $0 + $1.size }
                    HStack(spacing: 12) {
                        IconTile(symbol: f.icon, color: DS.color(for: c.id), size: 38)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.title).font(.headline)
                            Text(f.text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer(minLength: 6)
                        if c.scanning || !c.scanned { Shimmer(width: 56, height: 14) }
                        else { Text(Fmt.bytes(size)).font(.system(.headline, design: .rounded)).monospacedDigit() }
                    }
                    .padding(14)
                    .glassSurface(cornerRadius: 16)
                    .transition(.opacity)
                }
            }
        }
        .animation(DS.spring, value: cats.map(\.id))
    }

    // MARK: Советы

    private var hints: some View {
        let close = model.closeToFree
        return VStack(spacing: 10) {
            if close.size > 0 {
                hint(icon: "globe", color: .cyan,
                     title: tr("Close %@", close.names.joined(separator: ", ")),
                     text: tr("Close the browser to clear another %@ of cached files.", Fmt.bytes(close.size)),
                     button: tr("Check Again")) { model.rescan(ids: ["browsers"]) }
            }
            hint(icon: "app.badge.checkmark", color: .blue,
                 title: tr("Uninstall apps you no longer use"),
                 text: tr("Review their settings and temporary files before removing them."),
                 button: tr("Browse Apps")) { app.section = .uninstall }
            hint(icon: "slider.horizontal.3", color: .purple,
                 title: tr("Need more space?"),
                 text: tr("Pro mode includes a disk map, large files, simulators, virtual machines, and transfers to external drives."),
                 button: tr("Switch to Pro")) { withAnimation(DS.spring) { mode = .pro } }
        }
    }

    private func hint(icon: String, color: Color, title: String, text: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            IconTile(symbol: icon, color: color, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button(button, action: action).glassButton()
        }
        .padding(14)
        .glassSurface(cornerRadius: 16)
    }

    // MARK: Действие

    private func clean() {
        let items = model.simpleAll
        app.deletion = DeletionRequest(title: tr("Freeing Up Space"), items: items, onFinish: { results in
            let freed = results.filter { $0.ok }.reduce(Int64(0)) { $0 + $1.item.size }
            withAnimation(DS.spring) { app.lastSimpleFreed = freed }
            model.rescan(ids: Set(CleanupModel.simpleCategories))
            app.refreshVolume()
        }, simple: true)
    }
}
