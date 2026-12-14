import SwiftUI
import AppKit

@main
enum Main {
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--report") {
            CLIReport.run(categories: args.drop { $0 != "--report" }.dropFirst().first { !$0.hasPrefix("-") })
            exit(0)
        }
        if let i = args.firstIndex(of: "--selftest-clean"), i + 1 < args.count {
            CLIReport.selftestClean(path: args[i + 1])
            exit(0)
        }
        if let i = args.firstIndex(of: "--selftest-migrate"), i + 2 < args.count {
            CLIReport.selftestMigrate(src: args[i + 1], volume: args[i + 2])
            exit(0)
        }
        DiskCleanerApp.main()
    }
}

struct DiskCleanerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppState()
    @State private var cleanup = CleanupModel()
    @State private var overview = OverviewModel()
    @State private var migrate = MigrationModel()
    @State private var uninstall = UninstallModel()

    var body: some Scene {
        WindowGroup("DiskCleaner") {
            RootView()
                .environment(app)
                .environment(cleanup)
                .environment(overview)
                .environment(migrate)
                .environment(uninstall)
                .frame(minWidth: 1000, minHeight: 680)
        }
        .defaultSize(width: 1280, height: 840)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(before: .sidebar) {
                ModeCommands()
                Divider()
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct RootView: View {
    @Environment(AppState.self) private var app
    @Environment(OverviewModel.self) private var overview
    @Environment(CleanupModel.self) private var cleanup
    @Environment(UninstallModel.self) private var uninstall
    @Environment(MigrationModel.self) private var migrate
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("uiMode") private var mode: UIMode = .simple

    var body: some View {
        @Bindable var app = app
        NavigationSplitView {
            List(selection: $app.section) {
                Section {
                    ForEach(mode.sections) { s in
                        Label { Text(s.title(mode)) } icon: { Image(systemName: s.icon) }
                            .badge(badge(for: s))
                            .tag(s)
                    }
                } header: {
                    modePicker
                }
            }
            .listStyle(.sidebar)
            .animation(DS.spring, value: mode)
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
            .safeAreaInset(edge: .bottom) { sidebarFooter }
        } detail: {
            ZStack {
                AuroraBackground()
                Group {
                    switch app.section {
                    case .home: SimpleHomeView()
                    case .overview: OverviewView()
                    case .cleanup: CleanupView()
                    case .migrate: MigrateView()
                    case .uninstall: UninstallView()
                    }
                }
                .id(app.section)
                .transition(reduceMotion ? AnyTransition.opacity : AnyTransition(.blurReplace))
            }
            .animation(DS.spring, value: app.section)
        }
        .onChange(of: mode) { _, m in
            if !m.sections.contains(app.section) { app.section = m.start }
        }
        .sheet(item: $app.deletion) { req in
            DeletionSheet(request: req)
        }
        .task {
            // Подсчёт категорий только читает диск — запускаем сразу, чтобы «Обзор» показал, сколько можно освободить.
            if !cleanup.categories.contains(where: { $0.scanned || $0.scanning }) { cleanup.scanAll() }
            await DebugSnapshot.run(app: app, overview: overview, cleanup: cleanup, uninstall: uninstall, migrate: migrate)
        }
    }

    private func badge(for s: AppSection) -> Text? {
        if s == .cleanup, cleanup.selectedSize > 0 { return Text(Fmt.bytes(cleanup.selectedSize)) }
        if s == .home, cleanup.simpleSize > 0 { return Text(Fmt.bytes(cleanup.simpleSize)) }
        return nil
    }

    /// Переключатель режима — всегда на виду, в шапке бокового меню.
    private var modePicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker(tr("Mode"), selection: $mode.animation(DS.spring)) {
                ForEach(UIMode.allCases) { m in Text(m.title).tag(m) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help(tr("Simple offers one-step cleanup. Pro shows every tool and itemized results."))
            Text(mode == .simple ? tr("One-step cleanup") : tr("All tools and itemized results"))
                .font(.caption).foregroundStyle(.secondary)
                .textCase(nil)
        }
        .padding(.bottom, 8)
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let v = app.volume {
                HStack(spacing: 10) {
                    RingGauge(fraction: Double(v.used) / Double(max(v.total, 1)), lineWidth: 5,
                              color: Double(v.used) / Double(max(v.total, 1)) > 0.9 ? .red : .accentColor)
                        .frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Fmt.bytes(v.available)).font(.callout.weight(.semibold)).monospacedDigit()
                            .contentTransition(.numericText()).animation(DS.spring, value: v.available)
                        Text(tr("available on %@", v.name)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if mode == .pro {
                Button { NSWorkspace.shared.open(ActionLog.url) } label: {
                    Label(tr("Activity Log"), systemImage: "list.bullet.rectangle")
                }
                .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(cornerRadius: 16)
        .padding(10)
    }
}

/// Пункты меню «Вид» для смены режима.
struct ModeCommands: View {
    @AppStorage("uiMode") private var mode: UIMode = .simple
    var body: some View {
        Button(tr("Simple Mode")) { mode = .simple }.keyboardShortcut("1", modifiers: .command).disabled(mode == .simple)
        Button(tr("Pro Mode")) { mode = .pro }.keyboardShortcut("2", modifiers: .command).disabled(mode == .pro)
    }
}
