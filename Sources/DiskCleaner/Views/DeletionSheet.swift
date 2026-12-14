import SwiftUI
import AppKit

/// Предпросмотр и выполнение удаления. По умолчанию — в Корзину; безвозвратно — только с отдельным подтверждением.
/// Окно одного размера на всех этапах: проверка → предпросмотр → удаление → итог.
struct DeletionSheet: View {
    let request: DeletionRequest
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Phase { case checking, preview, running, done }
    enum RunState { case pending, working, done, failed }

    @State private var phase: Phase = .checking
    @State private var blocked: [String: String] = [:]
    @State private var mode: DeleteMode = .trash
    @State private var confirmPermanent = false
    @State private var confirmIrreversible = false
    @State private var results: [CleanResult] = []
    @State private var showList = false

    // Проверка
    @State private var checkStage = 0          // 0 — пути и программы, 1 — git, 2 — готово
    @State private var checkedPaths = 0
    @State private var checkedGit = 0
    @State private var gitTotal = 0

    // Удаление
    @State private var runState: [String: RunState] = [:]
    @State private var currentID: String?
    @State private var freed: Int64 = 0
    @State private var processed = 0
    @State private var startedAt = Date()
    @State private var runItems: [CleanItem] = []

    // Итог
    @State private var burst: Date?
    @State private var shownFreed: Int64 = 0
    @State private var trashEmptied = false
    @State private var confirmTrash = false

    private var allowed: [CleanItem] { request.items.filter { blocked[$0.id] == nil } }
    private var fileItems: [CleanItem] { allowed.filter { !$0.action.isIrreversible } }
    private var commandItems: [CleanItem] { allowed.filter { $0.action.isIrreversible } }
    private var blockedItems: [CleanItem] { request.items.filter { blocked[$0.id] != nil } }
    private func total(_ items: [CleanItem]) -> Int64 { items.reduce(0) { $0 + $1.size } }
    private var dangerous: Bool { mode == .permanent || !commandItems.isEmpty }

    private var canRun: Bool {
        guard !allowed.isEmpty else { return false }
        if mode == .permanent && !fileItems.isEmpty && !confirmPermanent { return false }
        if !commandItems.isEmpty && !confirmIrreversible { return false }
        return true
    }

    private var phaseColor: Color {
        switch phase {
        case .done: return .green
        case .checking: return .accentColor
        default: return dangerous ? .red : .accentColor
        }
    }

    var body: some View {
        ZStack {
            SheetBackdrop(color: phaseColor)
            VStack(alignment: .leading, spacing: 18) {
                header
                ZStack {
                    switch phase {
                    case .checking: checking.transition(.opacity)
                    case .preview: preview.transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
                    case .running: running.transition(.asymmetric(insertion: .scale(scale: 0.96).combined(with: .opacity), removal: .opacity))
                    case .done: doneView.transition(.scale(scale: 1.03).combined(with: .opacity))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(26)
            if let burst { ConfettiBurst(start: burst) }
        }
        .frame(width: request.simple ? 700 : 820, height: request.simple ? 600 : 660)
        .animation(reduceMotion ? nil : DS.spring, value: phase)
        .animation(DS.snappy, value: mode)
        .interactiveDismissDisabled(phase == .running)
        .task { await check() }
        .onReceive(NotificationCenter.default.publisher(for: DebugSnapshot.runDeletion)) { _ in
            if phase == .preview && canRun { run() }
        }
        .alert(tr("Empty the Trash?"), isPresented: $confirmTrash) {
            Button(tr("Empty Trash"), role: .destructive) {
                if Trash.empty() { withAnimation(DS.spring) { trashEmptied = true }; request.onTrashEmptied?() }
            }
            Button(tr("Cancel"), role: .cancel) {}
        } message: {
            Text(tr("Emptying the Trash permanently deletes its contents."))
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            IconTile(symbol: headerSymbol, color: phaseColor, size: 44)
                .contentTransition(.symbolEffect(.replace))
                .animation(DS.spring, value: phase)
            VStack(alignment: .leading, spacing: 2) {
                Text(request.title).font(.title2.bold())
                Text(subtitle).foregroundStyle(.secondary).contentTransition(.opacity)
            }
            Spacer()
            if phase == .running {
                Text(tr("%1$@ of %2$@", processed, runItems.count)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    .contentTransition(.numericText()).animation(DS.snappy, value: processed)
            }
        }
    }

    private var headerSymbol: String {
        switch phase {
        case .checking: return "checkmark.shield.fill"
        case .preview: return "list.bullet.rectangle.portrait.fill"
        case .running: return "trash.fill"
        case .done: return "checkmark"
        }
    }

    private var subtitle: String {
        switch phase {
        case .checking: return tr("Checking what can be removed")
        case .preview: return request.simple ? tr("Ready to remove") : tr("Review the items before proceeding")
        case .running: return mode == .trash && commandItems.isEmpty ? tr("Moving to Trash…") : tr("Deleting…")
        case .done: return results.allSatisfy({ $0.ok }) ? tr("Cleanup complete") : tr("Cleanup finished with issues")
        }
    }

    // MARK: Проверка безопасности

    private var checking: some View {
        VStack(spacing: 26) {
            Spacer(minLength: 0)
            ZStack {
                Circle().fill(Color.accentColor.opacity(0.10)).frame(width: 150, height: 150)
                Circle().strokeBorder(Color.accentColor.opacity(0.25), lineWidth: 2).frame(width: 150, height: 150)
                    .scaleEffect(reduceMotion ? 1 : 1.12).opacity(reduceMotion ? 1 : 0.0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 1.4).repeatForever(autoreverses: false), value: phase)
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 64, weight: .semibold))
                    .foregroundStyle(Color.accentColor.gradient)
                    .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
            }
            VStack(spacing: 12) {
                checkRow(tr("System paths, protected folders, and open apps"),
                         stage: 0, detail: tr("%1$@ of %2$@", checkedPaths, request.items.count))
                checkRow(tr("Git repositories with unsaved work"),
                         stage: 1, detail: gitTotal == 0 && checkStage >= 1 ? tr("No folders to check") : tr("%1$@ of %2$@", checkedGit, gitTotal))
            }
            .frame(maxWidth: 520)
            ProgressView(value: Double(checkedPaths + checkedGit), total: Double(max(request.items.count + gitTotal, 1)))
                .frame(maxWidth: 520)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }

    private func checkRow(_ title: String, stage: Int, detail: String) -> some View {
        HStack(spacing: 12) {
            Group {
                if checkStage > stage {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).transition(.scale.combined(with: .opacity))
                } else if checkStage == stage {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "circle.dotted").foregroundStyle(.tertiary)
                }
            }
            .font(.title3).frame(width: 24)
            Text(title)
            Spacer()
            Text(detail).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .glassSurface(cornerRadius: 14)
        .animation(DS.spring, value: checkStage)
    }

    @ViewBuilder
    private var preview: some View {
        if request.simple { simplePreview } else { proPreview }
    }

    private var simplePreview: some View {
        VStack(alignment: .leading, spacing: 16) {
            stat(tr("Recoverable space"), Fmt.bytes(total(allowed)), tr("Temporary files and folders: %@", allowed.count), .accentColor)
            VStack(alignment: .leading, spacing: 10) {
                point("arrow.uturn.backward.circle.fill", .green, tr("Items go to the Trash, where you can restore them."))
                point("checkmark.shield.fill", .green, tr("Apps will recreate these temporary files as needed. Documents, photos, passwords, and bookmarks stay intact."))
                if !blockedItems.isEmpty {
                    point("lock.fill", .orange, tr("%@ in-use or protected items will be skipped.", blockedItems.count))
                }
            }
            DisclosureGroup(isExpanded: $showList.animation(DS.spring)) {
                List {
                    ForEach(allowed) { row($0, note: nil, icon: "trash", tint: .secondary) }
                    ForEach(blockedItems) { row($0, note: blocked[$0.id], icon: "lock.fill", tint: .orange) }
                }
                .listStyle(.inset)
                .frame(height: 190)
                .clipShape(RoundedRectangle(cornerRadius: DS.innerCorner, style: .continuous))
            } label: {
                Text(tr("Show items to remove (%@)", allowed.count)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button(tr("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction).controlSize(.large)
                Button { run() } label: { Label(tr("Free Up Space"), systemImage: "sparkles") }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(allowed.isEmpty)
            }
        }
    }

    private func point(_ icon: String, _ color: Color, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.body)
    }

    private var proPreview: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                stat(tr("Items to Remove"), Fmt.bytes(total(allowed)), tr("Items: %@", allowed.count), dangerous ? .red : .accentColor)
                if !blockedItems.isEmpty {
                    stat(tr("Skipped"), Fmt.bytes(total(blockedItems)), tr("Protected items: %@", blockedItems.count), .orange)
                }
            }
            List {
                if !fileItems.isEmpty {
                    Section("\(mode == .trash ? tr("Move to Trash") : tr("Delete Permanently")) · \(Fmt.bytes(total(fileItems)))") {
                        ForEach(fileItems) { row($0, note: nil, icon: mode == .trash ? "trash" : "xmark.bin", tint: mode == .trash ? .secondary : .red) }
                    }
                }
                if !commandItems.isEmpty {
                    Section(tr("Permanently deleted by system tools · %@", Fmt.bytes(total(commandItems)))) {
                        ForEach(commandItems) { row($0, note: commandText($0), icon: "terminal", tint: .orange) }
                    }
                }
                if !blockedItems.isEmpty {
                    Section(tr("Items to Keep")) {
                        ForEach(blockedItems) { row($0, note: blocked[$0.id], icon: "lock.fill", tint: .orange) }
                    }
                }
            }
            .listStyle(.inset)
            .clipShape(RoundedRectangle(cornerRadius: DS.innerCorner, style: .continuous))

            if !fileItems.isEmpty {
                HStack(spacing: 12) {
                    Picker(tr("Removal Method"), selection: $mode) {
                        Label(tr("Move to Trash"), systemImage: "trash").tag(DeleteMode.trash)
                        Label(tr("Delete Permanently"), systemImage: "xmark.bin").tag(DeleteMode.permanent)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 280)
                    Text(mode == .trash ? tr("You can restore these files until you empty the Trash. Empty it to free up the space.")
                                        : tr("These files cannot be recovered."))
                        .font(.callout).foregroundStyle(mode == .trash ? Color.secondary : Color.red)
                }
                if mode == .permanent {
                    Toggle(tr("I understand that permanently deleted files cannot be recovered"), isOn: $confirmPermanent)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            if !commandItems.isEmpty {
                Toggle(tr("Confirm permanent removal of %@ items (simulators, runtimes, and VMs)", commandItems.count), isOn: $confirmIrreversible)
            }
            HStack {
                Spacer()
                Button(tr("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction).controlSize(.large)
                Button { run() } label: {
                    Label(mode == .trash && commandItems.isEmpty ? tr("Send to Trash") : tr("Delete"), systemImage: "trash")
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .tint(dangerous ? .red : .accentColor)
                .controlSize(.large)
                .disabled(!canRun)
            }
        }
    }

    // MARK: Удаление

    private var running: some View {
        let totalBytes = max(total(runItems), 1)
        let elapsed = Date().timeIntervalSince(startedAt)
        let perItem = processed > 0 ? elapsed / Double(processed) : 0
        let remain = perItem * Double(runItems.count - processed)
        return HStack(spacing: 24) {
            VStack(spacing: 16) {
                CleaningOrb(progress: Double(freed) / Double(totalBytes), done: false, color: phaseColor) {
                    VStack(spacing: 2) {
                        BigNumber(text: Fmt.bytes(freed), size: 30)
                        Text(tr("of %@", Fmt.bytes(totalBytes))).font(.callout).foregroundStyle(.secondary)
                        Text("\(Int(Double(freed) / Double(totalBytes) * 100))%")
                            .font(.system(.title3, design: .rounded).weight(.semibold)).foregroundStyle(phaseColor)
                            .contentTransition(.numericText())
                    }
                    .animation(DS.snappy, value: freed)
                }
                .frame(width: 270, height: 270)
                VStack(spacing: 4) {
                    Text(runItems.first { $0.id == currentID }?.title ?? tr("Preparing…"))
                        .font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        .contentTransition(.opacity)
                    Text(processed > 2 && remain > 3 ? tr("About %@ s remaining", Int(remain.rounded())) : " ")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                .frame(width: 290)
            }
            liveList
        }
    }

    /// Живой список: строки меняют статус, список сам едет к текущему элементу.
    private var liveList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(runItems) { item in
                        let st = runState[item.id] ?? .pending
                        HStack(spacing: 10) {
                            ZStack {
                                switch st {
                                case .pending: Image(systemName: "circle.dotted").foregroundStyle(.tertiary)
                                case .working: ProgressView().controlSize(.small)
                                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                        .transition(.scale(scale: 0.3).combined(with: .opacity))
                                case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                        .transition(.scale(scale: 0.3).combined(with: .opacity))
                                }
                            }
                            .frame(width: 20)
                            Text(item.title).lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(st == .done ? .secondary : .primary)
                            Spacer()
                            Text(st == .done ? "−\(Fmt.bytes(item.size))" : Fmt.bytes(item.size))
                                .font(.callout).monospacedDigit()
                                .foregroundStyle(st == .done ? Color.green : .secondary)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(st == .working ? phaseColor.opacity(0.12) : .clear,
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .animation(DS.snappy, value: st)
                        .id(item.id)
                    }
                }
                .padding(6)
            }
            .glassSurface(cornerRadius: 16)
            .onChange(of: currentID) { _, id in
                guard let id else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    // MARK: Итог

    private var doneView: some View {
        let ok = results.filter { $0.ok }
        let failed = results.filter { !$0.ok }
        let okBytes = total(ok.map { $0.item })
        let usedTrash = mode == .trash && ok.contains { !$0.item.action.isIrreversible }
        return VStack(spacing: 16) {
            Spacer(minLength: 0)
            CleaningOrb(progress: 1, done: true) { EmptyView() }
                .frame(width: 180, height: 180)
            VStack(spacing: 4) {
                Text(usedTrash ? tr("Moved to Trash") : tr("Space Freed")).foregroundStyle(.secondary)
                BigNumber(text: Fmt.bytes(shownFreed), size: 44).foregroundStyle(.green)
            }
            HStack(spacing: 12) {
                miniStat("\(ok.count)", tr("removed"), "checkmark.circle.fill", .green)
                if !blockedItems.isEmpty { miniStat("\(blockedItems.count)", tr("protected"), "lock.fill", .orange) }
                if !failed.isEmpty { miniStat("\(failed.count)", tr("failed"), "exclamationmark.triangle.fill", .red) }
            }
            if !failed.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(failed) { r in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(r.item.title).lineLimit(1)
                                    Text(r.message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 110)
                .glassSurface(cornerRadius: 14)
            }
            if usedTrash {
                HStack(spacing: 10) {
                    Image(systemName: trashEmptied ? "checkmark.circle.fill" : "info.circle.fill")
                        .foregroundStyle(trashEmptied ? .green : .secondary)
                        .contentTransition(.symbolEffect(.replace))
                    Text(trashEmptied ? tr("Space was freed when the Trash was emptied.") : tr("Empty the Trash to free up this space."))
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
            }
            Spacer(minLength: 0)
            Spacer(minLength: 0)
            HStack {
                if !request.simple {
                    Button(tr("Activity Log")) { NSWorkspace.shared.open(ActionLog.url) }.buttonStyle(.link)
                }
                Spacer()
                if usedTrash && !trashEmptied {
                    Button { confirmTrash = true } label: { Label(tr("Empty Trash…"), systemImage: "trash") }
                        .controlSize(.large)
                }
                Button(tr("Done")) { dismiss() }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity)
        .task(id: okBytes) { await countUp(to: okBytes) }
    }

    private func miniStat(_ value: String, _ title: String, _ icon: String, _ color: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(color)
            Text(value).font(.headline.monospacedDigit())
            Text(title).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .glassSurface(cornerRadius: 12)
    }

    /// Счётчик «досчитывает» до итога за ~0.9 с.
    private func countUp(to target: Int64) async {
        guard !reduceMotion else { shownFreed = target; return }
        let steps = 28
        for i in 1...steps {
            let f = 1 - pow(1 - Double(i) / Double(steps), 3) // ease-out
            withAnimation(.linear(duration: 0.03)) { shownFreed = Int64(Double(target) * f) }
            try? await Task.sleep(nanoseconds: 32_000_000)
        }
        shownFreed = target
    }

    private func stat(_ title: String, _ value: String, _ sub: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            BigNumber(text: value, size: 30).foregroundStyle(color)
            Text(sub).font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: DS.innerCorner, style: .continuous))
    }

    private func row(_ item: CleanItem, note: String?, icon: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).lineLimit(1).truncationMode(.middle)
                Text(note ?? (item.urls.count == 1 ? item.urls[0].tildePath : item.detail))
                    .font(.caption).foregroundStyle(icon == "lock.fill" ? Color.orange : .secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(Fmt.bytes(item.size)).monospacedDigit()
        }
    }

    private func commandText(_ item: CleanItem) -> String {
        if case .command(let exe, let args) = item.action { return "\(exe) \(args.joined(separator: " "))" }
        return ""
    }

    // MARK: Логика

    private func check() async {
        let items = request.items
        // Этап 1: системные пути, защищённые папки, открытые программы — быстро.
        var out: [String: String] = [:]
        for (i, item) in items.enumerated() {
            if let r = Cleaner.precheck(item) { out[item.id] = r }
            if i % 8 == 0 || i == items.count - 1 { checkedPaths = i + 1; await Task.yield() }
        }
        checkedPaths = items.count
        let dirs = items.filter { out[$0.id] == nil && $0.urls.contains { $0.isDirectory } }
        withAnimation(DS.spring) { checkStage = 1; gitTotal = dirs.count }
        // Этап 2: git — в фоне, с живым счётчиком.
        for (i, item) in dirs.enumerated() {
            let problem: String? = await Task.detached(priority: .userInitiated) {
                for u in item.urls where u.isDirectory { if let g = GitGuard.check(u) { return g } }
                return nil
            }.value
            if let problem { out[item.id] = problem }
            checkedGit = i + 1
        }
        withAnimation(DS.spring) { checkStage = 2 }
        blocked = out
        try? await Task.sleep(nanoseconds: reduceMotion ? 0 : 350_000_000)
        phase = .preview
    }

    private func run() {
        let items = allowed
        let m = mode
        runItems = items
        runState = [:]
        freed = 0; processed = 0; startedAt = Date()
        phase = .running
        Task.detached(priority: .userInitiated) {
            let slow = ProcessInfo.processInfo.environment["DISKCLEANER_SLOWDELETE"] != nil
            let res = Cleaner.execute(items, mode: m, recheck: { _ in nil }, onProgress: { _, item in
                Task { @MainActor in currentID = item.id; runState[item.id] = .working }
                if slow { usleep(120_000) } // только для отладочных снимков
            }, onItemDone: { r in
                Task { @MainActor in
                    runState[r.item.id] = r.ok ? .done : .failed
                    processed += 1
                    if r.ok { freed += r.item.size }
                }
            })
            // Короткая пауза, чтобы последние строки успели отрисоваться.
            try? await Task.sleep(nanoseconds: 400_000_000)
            await MainActor.run {
                results = res
                phase = .done
                if res.contains(where: { $0.ok }) { burst = Date() }
                request.onFinish?(res)
            }
        }
    }
}
