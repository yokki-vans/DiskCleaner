import SwiftUI
import AppKit
import Observation

@MainActor @Observable
final class MigrationModel {
    enum StepState: Equatable { case pending, running, done, failed(String), skipped }

    var source: URL?
    var info: Migrator.SourceInfo?
    var analyzing = false
    var volumes: [VolumeInfo] = []
    var targetID: String?
    var folderName = tr("DiskCleaner Transfer")
    var checksums = true
    var deleteOriginal = true
    var deleteMode: DeleteMode = .trash
    var leaveSymlink = false

    var running = false
    var steps: [(title: String, state: StepState)] = []
    var progressBytes: Int64 = 0
    var progressTotal: Int64 = 1
    var log: [String] = []
    var resultPath: URL?
    private var progress = ScanProgress()
    private var process: Process?

    var target: VolumeInfo? { volumes.first { $0.id == targetID } }

    var method: Migrator.Method? {
        guard let info, let target else { return nil }
        return Migrator.chooseMethod(source: info, target: target)
    }

    var destination: URL? {
        guard let source, let target, let method else { return nil }
        let dir = target.url.appendingPathComponent(folderName)
        if case .tar = method { return dir.appendingPathComponent(source.lastPathComponent + ".tar") }
        return dir.appendingPathComponent(source.lastPathComponent)
    }

    var problems: [String] {
        var p: [String] = []
        guard let source, let info, let target else { return p }
        if info.size + 200_000_000 > target.available { p.append(tr("%1$@ needs %2$@ of free space. %3$@ is available.", target.name, Fmt.bytes(info.size), Fmt.bytes(target.available))) }
        if target.isFAT32 && info.largestFile >= 4_294_967_295 { p.append(tr("FAT32 supports files smaller than 4 GB.")) }
        if target.isFAT32, case .tar = method, info.logicalBytes >= 4_294_967_295 { p.append(tr("This archive is too large for FAT32 (4 GB limit).")) }
        if let d = destination, d.exists { p.append(tr("%@ already exists. Rename the destination folder.", d.path)) }
        if source.path.hasPrefix("/Volumes/") { p.append(tr("The source is already on an external drive.")) }
        if deleteOriginal, let r = SafetyGuard.check(source, scope: [.userContent]).reason {
            p.append(tr("The original cannot be removed (%@). Turn off “Remove the original after verification” or choose a different folder.", r))
        }
        return p
    }

    func refreshVolumes() {
        volumes = VolumeInfo.external
        if target == nil { targetID = volumes.max { $0.available < $1.available }?.id }
    }

    func setSource(_ url: URL) {
        source = url
        info = nil
        steps = []
        log = []
        resultPath = nil
        analyzing = true
        Task.detached {
            let i = Migrator.analyze(url)
            await MainActor.run { self.info = i; self.analyzing = false }
        }
    }

    func pickSource() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = true
        p.treatsFilePackagesAsDirectories = false
        p.directoryURL = homeURL
        p.prompt = tr("Choose")
        if p.runModal() == .OK, let u = p.url { setSource(u) }
    }

    func cancel() {
        progress.cancel.set()
        process?.terminate()
    }

    private func setStep(_ i: Int, _ s: StepState) { steps[i].state = s }
    private func say(_ s: String) { log.append(s); ActionLog.write("MIGRATE \(s)") }

    func start() {
        guard let source, let target, let method, let dst = destination, let info else { return }
        running = true
        progress = ScanProgress()
        steps = [(tr("Copy"), .pending), (tr("Verify Copy"), .pending),
                 (tr("Remove Original"), deleteOriginal ? .pending : .skipped)]
        if leaveSymlink && deleteOriginal && method == .copy { steps.append((tr("Create Link at Source"), .pending)) }
        let opts = (checksums, deleteOriginal, deleteMode, leaveSymlink && method == .copy)
        let p = progress
        say("\(source.path) → \(dst.path) (\(method.title))")

        Task.detached(priority: .userInitiated) {
            func ui(_ f: @escaping @MainActor () -> Void) async { await MainActor.run { f() } }
            do {
                try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            } catch {
                await ui { self.setStep(0, .failed(error.localizedDescription)); self.running = false }
                return
            }
            // 1. Копирование с опросом прогресса
            await ui { self.setStep(0, .running); self.progressTotal = max(info.size, 1); self.progressBytes = 0 }
            let proc = Process()
            var env = ProcessInfo.processInfo.environment
            env["COPYFILE_DISABLE"] = "1"
            proc.environment = env
            switch method {
            case .copy:
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                proc.arguments = (target.lacksUnixSemantics ? ["--norsrc", "--noextattr", "--noqtn", "--noacl"] : []) + [source.path, dst.path]
            case .tar:
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
                proc.arguments = ["-cf", dst.path, "-C", source.deletingLastPathComponent().path, source.lastPathComponent]
            }
            let errPipe = Pipe()
            proc.standardError = errPipe
            proc.standardOutput = FileHandle.nullDevice
            await ui { self.process = proc }
            do { try proc.run() } catch {
                await ui { self.setStep(0, .failed(error.localizedDescription)); self.running = false }
                return
            }
            while proc.isRunning {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                let done: Int64 = method == .copy ? DirScanner.size(of: dst)
                    : ((try? FileManager.default.attributesOfItem(atPath: dst.path)[.size] as? NSNumber)?.int64Value ?? 0)
                await ui { self.progressBytes = done }
            }
            let errText = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            if proc.terminationStatus != 0 || p.cancel.isSet {
                try? FileManager.default.removeItem(at: dst)
                let msg = p.cancel.isSet ? tr("canceled, partial copy removed") : tr("error: %@", errText.prefix(300))
                await ui { self.setStep(0, .failed(msg)); self.say(tr("Copy: %@", msg)); self.running = false }
                return
            }
            await ui { self.setStep(0, .done); self.say(tr("Copy complete")) }

            // 2. Проверка
            await ui { self.setStep(1, .running); self.progressBytes = 0; self.progressTotal = max(info.logicalBytes, 1) }
            let poll = Task { @MainActor in
                while !Task.isCancelled { self.progressBytes = p.snapshot.bytes; try? await Task.sleep(nanoseconds: 300_000_000) }
            }
            let verify: (ok: Bool, message: String)
            switch method {
            case .copy: verify = Migrator.verifyCopy(src: source, dst: dst, checksums: opts.0, progress: p)
            case .tar: verify = Migrator.verifyTar(src: source, tar: dst, checksums: opts.0, progress: p)
            }
            poll.cancel()
            guard verify.ok else {
                await ui { self.setStep(1, .failed(verify.message)); self.say(tr("Verification failed (%@). The original was kept.", verify.message))
                    self.running = false }
                return
            }
            await ui { self.setStep(1, .done); self.say(tr("Verification: %@", verify.message)); self.resultPath = dst }

            // 3. Удаление оригинала
            guard opts.1 else { await ui { self.running = false }; return }
            await ui { self.setStep(2, .running) }
            let item = CleanItem(id: source.path, title: source.lastPathComponent, size: info.size,
                                 action: .files([source]), scope: [.userContent])
            let res = Cleaner.execute([item], mode: opts.2, recheck: { _ in nil }, onProgress: { _, _ in }).first
            guard let res, res.ok else {
                let m = res?.message ?? tr("error")
                await ui { self.setStep(2, .failed(m)); self.say(tr("The original could not be removed: %@", m)); self.running = false }
                return
            }
            await ui { self.setStep(2, .done); self.say(tr("Original %@", opts.2 == .trash ? tr("moved to the Trash") : tr("deleted permanently"))) }

            // 4. Символьная ссылка
            if opts.3 {
                do {
                    try FileManager.default.createSymbolicLink(at: source, withDestinationURL: dst)
                    await ui { self.setStep(3, .done); self.say(tr("Link %1$@ → %2$@", source.path, dst.path)) }
                } catch {
                    await ui { self.setStep(3, .failed(error.localizedDescription)) }
                }
            }
            await ui { self.running = false }
        }
    }
}

struct MigrateView: View {
    @Environment(AppState.self) private var app
    @Environment(MigrationModel.self) private var model
    @State private var confirm = false

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(alignment: .leading, spacing: DS.gap) {
                PageHeader(title: tr("Move to an External Drive"),
                           subtitle: tr("Copy files, verify the copy, then decide whether to keep the original."))
                if !model.steps.isEmpty { progressCard.transition(.move(edge: .top).combined(with: .opacity)) }
                step(1, tr("Source"), done: model.info != nil) { sourceContent }
                step(2, tr("Destination"), done: model.target != nil) { targetContent }
                step(3, tr("Options"), done: model.destination != nil && model.problems.isEmpty) { optionsContent }
                ForEach(model.problems, id: \.self) { p in
                    Label(p, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: DS.innerCorner, style: .continuous))
                }
            }
            .padding(.horizontal, 28).padding(.top, 22).padding(.bottom, 100)
            .animation(DS.spring, value: model.steps.count)
            .animation(DS.spring, value: model.problems)
        }
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom) { actionBar }
        .onAppear {
            model.refreshVolumes()
            if let s = app.migrationSource {
                app.migrationSource = nil
                if !model.running { model.setSource(s) }
            }
        }
        .alert(tr("Start the transfer?"), isPresented: $confirm) {
            Button(tr("Start Transfer")) { model.start() }
            Button(tr("Cancel"), role: .cancel) {}
        } message: {
            Text("\(model.source?.tildePath ?? "") → \(model.destination?.path ?? "")\n" +
                 (model.deleteOriginal ? tr("After verification, the original will be %@.", model.deleteMode == .trash ? tr("moved to the Trash") : tr("permanently deleted")) : tr("The original will stay in place.")))
        }
    }

    // MARK: Шаги

    private func step<C: View>(_ n: Int, _ title: String, done: Bool, @ViewBuilder content: () -> C) -> some View {
        HStack(alignment: .top, spacing: 16) {
            ZStack {
                Circle().fill(done ? Color.accentColor : Color.primary.opacity(0.1)).frame(width: 30, height: 30)
                if done { Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.white) }
                else { Text("\(n)").font(.headline).foregroundStyle(.secondary) }
            }
            .animation(DS.spring, value: done)
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.title3.weight(.semibold))
                content()
            }
        }
        .card(padding: 20)
    }

    @ViewBuilder
    private var sourceContent: some View {
        HStack(spacing: 14) {
            if let s = model.source {
                Image(nsImage: NSWorkspace.shared.icon(forFile: s.path)).resizable().frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(s.lastPathComponent).font(.headline)
                    Text(s.deletingLastPathComponent().tildePath).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    if model.analyzing {
                        HStack(spacing: 6) { ProgressView().controlSize(.mini); Text(tr("Analyzing…")).font(.caption).foregroundStyle(.secondary) }
                    } else if let i = model.info {
                        HStack(spacing: 6) {
                            Pill(text: Fmt.bytes(i.size), color: .accentColor)
                            Pill(text: tr("Files: %@", i.files.formatted()))
                            if i.symlinks > 0 { Pill(text: tr("Links: %@", i.symlinks), color: .orange) }
                            if !i.bundles.isEmpty { Pill(text: tr("Bundles: %@", i.bundles.prefix(2).joined(separator: ", ")), color: .purple) }
                        }
                    }
                }
            } else {
                Image(systemName: "folder.badge.questionmark").font(.system(size: 32)).foregroundStyle(.secondary)
                Text(tr("Choose a file or folder. You can also start a transfer from the Disk Overview context menu."))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(model.source == nil ? tr("Choose…") : tr("Change…")) { model.pickSource() }
                .glassButton().disabled(model.running)
        }
    }

    @ViewBuilder
    private var targetContent: some View {
        @Bindable var model = model
        if model.volumes.isEmpty {
            HStack {
                Image(systemName: "externaldrive.badge.xmark").font(.title).foregroundStyle(.secondary)
                Text(tr("Connect an external drive")).foregroundStyle(.secondary)
                Spacer()
                Button { model.refreshVolumes() } label: { Label(tr("Refresh"), systemImage: "arrow.clockwise") }
            }
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 12)], spacing: 12) {
                ForEach(model.volumes) { v in volumeTile(v) }
            }
            HStack(spacing: 8) {
                Text(tr("Destination Folder")).foregroundStyle(.secondary)
                TextField(tr("Destination Folder"), text: $model.folderName).textFieldStyle(.roundedBorder).frame(maxWidth: 280)
                Spacer()
                Button { model.refreshVolumes() } label: { Image(systemName: "arrow.clockwise") }
                    .help(tr("Refresh available drives")).accessibilityLabel(tr("Refresh available drives"))
            }
            if let m = model.method {
                Group {
                    switch m {
                    case .copy: Label(tr("Copy the folder as-is"), systemImage: "doc.on.doc")
                    case .tar(let why): Label(tr("Create a TAR archive: %@", why), systemImage: "archivebox")
                    }
                }
                .font(.callout).foregroundStyle(.secondary)
            }
            if let d = model.destination {
                Text(d.path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }

    private func volumeTile(_ v: VolumeInfo) -> some View {
        let selected = model.targetID == v.id
        let usedFrac = Double(v.total - v.available) / Double(max(v.total, 1))
        return Button { withAnimation(DS.snappy) { model.targetID = v.id } } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "externaldrive.fill")
                        .font(.title2).foregroundStyle(selected ? Color.accentColor : .secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(v.name).font(.headline).lineLimit(1)
                        Text(v.fsType.uppercased() + (v.lacksUnixSemantics ? tr(" · symbolic links unavailable") : "")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3).foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.5))
                        .contentTransition(.symbolEffect(.replace))
                }
                CapacityBar(fraction: usedFrac, color: usedFrac > 0.9 ? .red : .accentColor)
                Text(tr("%1$@ available of %2$@", Fmt.bytes(v.available), Fmt.bytes(v.total))).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(14)
            .background(selected ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.03),
                        in: RoundedRectangle(cornerRadius: DS.innerCorner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.innerCorner, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: selected ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverLift()
        .accessibilityLabel(tr("%1$@, %2$@ available", v.name, Fmt.bytes(v.available)))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var optionsContent: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 10) {
            Toggle(tr("Verify SHA-256 checksums (takes longer)"), isOn: $model.checksums)
            Toggle(tr("Remove the original after verification"), isOn: $model.deleteOriginal.animation(DS.snappy))
            if model.deleteOriginal {
                Picker(tr("Original"), selection: $model.deleteMode) {
                    Text(tr("Move to Trash")).tag(DeleteMode.trash)
                    Text(tr("Delete Permanently")).tag(DeleteMode.permanent)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 280).padding(.leading, 22)
                if model.method == .copy {
                    Toggle(tr("Leave a symbolic link to the copy"), isOn: $model.leaveSymlink).padding(.leading, 22)
                }
            }
        }
    }

    // MARK: Ход переноса

    private var progressCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr("Transfer Progress")).font(.title3.weight(.semibold))
            HStack(spacing: 0) {
                ForEach(Array(model.steps.enumerated()), id: \.offset) { i, s in
                    VStack(spacing: 8) {
                        stepIcon(s.state).frame(height: 30)
                        Text(s.title).font(.callout.weight(.medium)).multilineTextAlignment(.center)
                        if case .failed(let m) = s.state { Text(m).font(.caption).foregroundStyle(.red).lineLimit(3).multilineTextAlignment(.center) }
                    }
                    .frame(maxWidth: .infinity)
                    if i < model.steps.count - 1 {
                        Rectangle().fill(s.state == .done ? Color.green : Color.primary.opacity(0.12))
                            .frame(height: 2).frame(maxWidth: 60).padding(.bottom, 30)
                    }
                }
            }
            if model.running, model.progressTotal > 1 {
                VStack(alignment: .leading, spacing: 4) {
                    CapacityBar(fraction: Double(model.progressBytes) / Double(model.progressTotal), height: 8)
                    Text(tr("%1$@ of %2$@", Fmt.bytes(model.progressBytes), Fmt.bytes(model.progressTotal))).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if let r = model.resultPath {
                Button { NSWorkspace.shared.activateFileViewerSelecting([r]) } label: { Label(tr("Show Copy in Finder"), systemImage: "folder") }
                    .buttonStyle(.link)
            }
            if !model.log.isEmpty {
                DisclosureGroup(tr("Details")) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(model.log, id: \.self) { Text($0).font(.caption.monospaced()).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .card(padding: 20)
    }

    @ViewBuilder
    private func stepIcon(_ s: MigrationModel.StepState) -> some View {
        switch s {
        case .pending: Image(systemName: "circle.dotted").font(.title2).foregroundStyle(.secondary)
        case .running: ProgressView().controlSize(.regular)
        case .done: Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green).symbolEffect(.bounce, value: true)
        case .failed: Image(systemName: "xmark.octagon.fill").font(.title2).foregroundStyle(.red)
        case .skipped: Image(systemName: "minus.circle").font(.title2).foregroundStyle(.secondary)
        }
    }

    private var actionBar: some View {
        HStack {
            Spacer()
            FloatingActionBar {
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.source?.lastPathComponent ?? tr("No source selected")).font(.headline).lineLimit(1)
                    Text(model.target.map { "→ \($0.name)" } ?? tr("Choose a drive")).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: 260, alignment: .leading)
                if model.running {
                    Button(tr("Cancel Transfer")) { model.cancel() }.controlSize(.large)
                }
                Button { confirm = true } label: { Label(tr("Transfer…"), systemImage: "arrow.right.doc.on.clipboard").padding(.horizontal, 6) }
                    .prominentGlassButton().controlSize(.large)
                    .disabled(model.running || model.destination == nil || model.info == nil || !model.problems.isEmpty)
            }
            .fixedSize()
            Spacer()
        }
    }
}
