import SwiftUI
import AppKit

struct CleanupView: View {
    @Environment(AppState.self) private var app
    @Environment(CleanupModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.gap) {
                PageHeader(title: tr("Cleanup"), subtitle: tr("Choose categories and review the full list before removing files."))
                summaryCard
                VStack(spacing: 12) {
                    ForEach(model.categories) { c in CategoryCard(cat: c) }
                }
            }
            .padding(.horizontal, 28).padding(.top, 22).padding(.bottom, 100)
        }
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom) { actionBar }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if model.isScanning {
                    Button { model.cancel() } label: { Label(tr("Stop"), systemImage: "stop.fill") }
                } else {
                    Button { model.scanAll() } label: { Label(tr("Rescan"), systemImage: "arrow.clockwise") }
                        .help(tr("Scan all categories again"))
                }
            }
        }
        .onAppear {
            if !model.categories.contains(where: { $0.scanned || $0.scanning }) { model.scanAll() }
        }
    }

    // MARK: Сводка

    private var summaryCard: some View {
        let enabled = model.categories.filter { $0.enabled && $0.scanned }
        let found = model.categories.filter { $0.scanned }.reduce(Int64(0)) { $0 + $1.totalSize }
        let selected = model.selectedSize
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr("Selected for cleanup")).foregroundStyle(.secondary)
                    BigNumber(text: Fmt.bytes(selected), size: 40)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(tr("Total found")).foregroundStyle(.secondary)
                    BigNumber(text: Fmt.bytes(found), size: 22).foregroundStyle(.secondary)
                }
            }
            // Из чего складывается выбранное
            let parts = enabled.filter { $0.selectedSize > 0 }.sorted { $0.selectedSize > $1.selectedSize }
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach(parts) { c in
                        Rectangle().fill(DS.color(for: c.id).gradient)
                            .frame(width: max(4, (g.size.width - CGFloat(parts.count * 2)) * CGFloat(Double(c.selectedSize) / Double(max(selected, 1)))))
                            .help("\(c.def.title): \(Fmt.bytes(c.selectedSize))")
                    }
                    Spacer(minLength: 0)
                }
                .background(Color.primary.opacity(0.07))
                .clipShape(Capsule())
            }
            .frame(height: 12)
            .animation(DS.spring, value: selected)
            HStack(spacing: 14) {
                ForEach(parts) { c in
                    HStack(spacing: 6) {
                        Circle().fill(DS.color(for: c.id)).frame(width: 8, height: 8)
                        Text(c.def.title).foregroundStyle(.secondary)
                        Text(Fmt.bytes(c.selectedSize)).monospacedDigit()
                    }
                    .font(.caption)
                }
            }
            if model.isScanning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(tr("Scanning categories (%1$@ of %2$@)", model.categories.filter { $0.scanned && !$0.scanning }.count, model.categories.count))
                        .font(.callout).foregroundStyle(.secondary)
                }
                .transition(.opacity)
            }
        }
        .card(padding: 22)
        .animation(DS.spring, value: model.isScanning)
    }

    // MARK: Плавающая панель

    private var actionBar: some View {
        let items = model.selectedItems
        return HStack {
            Spacer()
            FloatingActionBar {
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(Fmt.bytes(model.selectedSize))").font(.headline).monospacedDigit()
                        .contentTransition(.numericText()).animation(DS.spring, value: model.selectedSize)
                    Text(tr("%@ items · Move to Trash", items.count)).font(.caption).foregroundStyle(.secondary)
                }
                Button {
                    app.deletion = DeletionRequest(title: tr("Cleanup"), items: items) { results in
                        let ids = Set(model.categories.filter { c in c.items.contains { i in results.contains { $0.item.id == i.id } } }.map { $0.id })
                        model.rescan(ids: ids)
                        app.refreshVolume()
                    }
                } label: {
                    Label(tr("Clean Up…"), systemImage: "trash").padding(.horizontal, 6)
                }
                .prominentGlassButton()
                .controlSize(.large)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(items.isEmpty || model.isScanning)
            }
            .fixedSize()
            Spacer()
        }
    }
}

// MARK: - Карточка категории

struct CategoryCard: View {
    @Bindable var cat: CategoryState
    @State private var visibleCount = 50
    @Environment(CleanupModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let color = DS.color(for: cat.id)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                IconTile(symbol: cat.def.icon, color: cat.enabled ? color : .gray, size: 40)
                    .saturation(cat.enabled ? 1 : 0.2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(cat.def.title).font(.headline)
                    Text(cat.def.summary).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 12)
                sizeView
                Toggle("", isOn: $cat.enabled.animation(DS.snappy))
                    .toggleStyle(.switch).labelsHidden()
                    .accessibilityLabel(tr("Enable %@", cat.def.title))
                Image(systemName: "chevron.right")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(cat.expanded ? 90 : 0))
                    .frame(width: 20)
                    .opacity(cat.items.isEmpty && cat.note == nil ? 0.3 : 1)
            }
            .padding(16)
            .contentShape(Rectangle())
            .onTapGesture {
                guard !(cat.items.isEmpty && cat.note == nil) else { return }
                withAnimation(reduceMotion ? nil : DS.spring) { cat.expanded.toggle() }
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(cat.expanded ? tr("Hide items") : tr("Show items"))

            if cat.expanded {
                Divider().padding(.horizontal, 16)
                details.transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .glassSurface(cornerRadius: 18, tint: cat.enabled && cat.selectedSize > 0 ? color : nil)
        .opacity(cat.enabled ? 1 : 0.7)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder
    private var sizeView: some View {
        if cat.scanning {
            VStack(alignment: .trailing, spacing: 4) { Shimmer(width: 70, height: 16); Shimmer(width: 50, height: 10) }
        } else if cat.scanned {
            let sel = cat.selectedItems.filter { model.liveBlock($0) == nil }.reduce(Int64(0)) { $0 + $1.size }
            VStack(alignment: .trailing, spacing: 1) {
                Text(Fmt.bytes(cat.totalSize)).font(.system(.title3, design: .rounded).weight(.semibold)).monospacedDigit()
                    .contentTransition(.numericText())
                Text(sel == cat.totalSize ? tr("All selected") : tr("Selected: %@", Fmt.bytes(sel)))
                    .font(.caption).foregroundStyle(.secondary).contentTransition(.numericText())
            }
            .animation(DS.spring, value: sel)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let note = cat.note {
                Label(note, systemImage: "info.circle.fill").font(.callout).foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            }
            if !cat.items.isEmpty {
                HStack(spacing: 14) {
                    Button(tr("Select All")) {
                        withAnimation(DS.snappy) { cat.selected = Set(cat.items.filter { model.liveBlock($0) == nil }.map { $0.id }) }
                    }
                    Button(tr("Deselect All")) { withAnimation(DS.snappy) { cat.selected = [] } }
                    Spacer()
                    Text(tr("Items: %@", cat.items.count)).foregroundStyle(.secondary)
                }
                .buttonStyle(.link).font(.callout)
                .padding(.vertical, 4)
                // Обычный VStack, а не LazyVStack: ленивый список внутри внешней прокрутки каждый раз
                // пересчитывает оценочную высоту строк, и прокрутка отскакивает назад. Длинные списки — порциями.
                VStack(spacing: 1) {
                    ForEach(cat.items.prefix(visibleCount)) { item in ItemRow(cat: cat, item: item) }
                }
                if cat.items.count > visibleCount {
                    let more = min(100, cat.items.count - visibleCount)
                    Button {
                        withAnimation(DS.spring) { visibleCount += more }
                    } label: {
                        Label(tr("Show %1$@ more of %2$@", more, cat.items.count - visibleCount), systemImage: "chevron.down")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderless)
                    .padding(.vertical, 6)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }
}

struct ItemRow: View {
    @Bindable var cat: CategoryState
    let item: CleanItem
    @Environment(CleanupModel.self) private var model
    @State private var hovering = false

    var body: some View {
        let block = model.liveBlock(item)
        let isOn = Binding(get: { cat.selected.contains(item.id) },
                           set: { on in if on { cat.selected.insert(item.id) } else { cat.selected.remove(item.id) } })
        HStack(spacing: 10) {
            Toggle("", isOn: isOn).labelsHidden().disabled(block != nil)
                .accessibilityLabel(item.title)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.title).lineLimit(1).truncationMode(.middle)
                    if item.action.isIrreversible { Pill(text: tr("permanent"), color: .orange) }
                }
                if let block {
                    Label(block, systemImage: "lock.fill").font(.caption).foregroundStyle(.orange).lineLimit(1)
                } else {
                    Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer()
            if let d = item.date { Text(Fmt.date.string(from: d)).font(.caption).foregroundStyle(.tertiary) }
            Text(Fmt.bytes(item.size)).monospacedDigit().frame(width: 84, alignment: .trailing)
            if let u = item.urls.first {
                Button { NSWorkspace.shared.activateFileViewerSelecting([u]) } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .opacity(hovering ? 1 : 0)
                    .help(tr("Show in Finder"))
                    .accessibilityLabel(tr("Show in Finder"))
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(hovering ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onHover { h in withAnimation(DS.snappy) { hovering = h } }
        .onTapGesture { if block == nil { withAnimation(DS.snappy) { isOn.wrappedValue.toggle() } } }
        .opacity(block != nil ? 0.75 : 1)
    }
}
