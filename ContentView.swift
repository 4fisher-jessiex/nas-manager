import SwiftUI
import UIKit

/// 底部 Tab 原生界面：首页 / 文件 / 照片 / 设置。
struct ContentView: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var monitor: ConnectionMonitor
    @State private var selection = 0
    @State private var visitedFiles = false
    @State private var visitedPhotos = false

    var body: some View {
        TabView(selection: $selection) {
            HomeView(selection: $selection)
                .tabItem { Label("首页", systemImage: "house.fill") }
                .tag(0)

            Group {
                if visitedFiles {
                    webTab(title: "文件",
                           path: "/?launchApp=SYNO.SDS.App.FileStation3.Instance",
                           mode: .desktopFit)
                } else {
                    placeholder(title: "文件")
                }
            }
            .tabItem { Label("文件", systemImage: "folder.fill") }
            .tag(1)

            Group {
                if visitedPhotos {
                    webTab(title: "照片", path: "/photo/", mode: .mobile)
                } else {
                    placeholder(title: "照片")
                }
            }
            .tabItem { Label("照片", systemImage: "photo.on.rectangle.angled") }
            .tag(2)

            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
                .tag(3)
        }
        .onChange(of: selection) { _, newValue in
            if newValue == 1 { visitedFiles = true }
            if newValue == 2 { visitedPhotos = true }
        }
        .task {
            // 启动先选线，之后每 45 秒复测：断线自动切备用，恢复自动接上。
            while !Task.isCancelled {
                await monitor.refresh()
                try? await Task.sleep(for: .seconds(45))
            }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.willEnterForegroundNotification)) { _ in
            Task { await monitor.refresh() }
        }
    }

    /// 网页 Tab：线路/地址变化时用 id 重建，自动走新线路（同线路不重载，保登录）。
    @ViewBuilder
    private func webTab(title: String, path: String, mode: WebMode) -> some View {
        if let urls = monitor.urls(path: path) {
            DSMWebView(title: title, primaryURL: urls.primary,
                       fallbackURL: urls.fallback, mode: mode)
                .id("\(title)-\(monitor.route.rawValue)-\(settings.lanHost)-\(settings.tailscaleHost)-\(settings.port)")
        } else {
            placeholder(title: title)
        }
    }

    private func placeholder(title: String) -> some View {
        VStack(spacing: 16) {
            ProgressView()
                .controlSize(.large)
            Text("正在连接 NAS…")
                .font(.headline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 首页

struct HomeView: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var monitor: ConnectionMonitor
    @Binding var selection: Int
    @State private var openPage: OpenPage?

    struct OpenPage: Identifiable {
        let id = UUID()
        let title: String
        let primary: URL
        let fallback: URL?
        let mode: WebMode
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    statusCard
                    if monitor.bothOffline {
                        Label("两个地址都连不上。在外面请先打开 Tailscale；在家请确认连的是家里 WiFi。",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.headline)
                            .foregroundStyle(.orange)
                            .padding()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.orange.opacity(0.12),
                                        in: RoundedRectangle(cornerRadius: 16))
                    }
                    openDSMButton
                    quickGrid
                    routeButtons
                }
                .padding()
            }
            .navigationTitle("NAS管家")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await monitor.refresh() } } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.title3)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("重新检测")
                }
            }
            .sheet(item: $openPage) { page in
                DSMWebView(title: page.title, primaryURL: page.primary,
                           fallbackURL: page.fallback, mode: page.mode,
                           onClose: { openPage = nil })
            }
            .refreshable { await monitor.refresh() }
        }
    }

    // MARK: 状态卡

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("群晖 DS920")
                        .font(.largeTitle.bold())
                        .foregroundStyle(.white)
                    Text(headlineStatus)
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.9))
                }
                Spacer()
                Image(systemName: "externaldrive.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.white.opacity(0.9))
            }
            HStack(spacing: 8) {
                Image(systemName: monitor.route == .lan ? "house.fill" : "globe")
                Text("当前走：\(monitor.route.title)")
                    .font(.headline.bold())
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.white.opacity(0.22), in: Capsule())

            VStack(spacing: 12) {
                statusRow(name: "家里（局域网）", host: settings.lanHost,
                          state: monitor.lanState, isCurrent: monitor.route == .lan)
                Divider().overlay(.white.opacity(0.35))
                statusRow(name: "外面（Tailscale）", host: settings.tailscaleHost,
                          state: monitor.tsState, isCurrent: monitor.route == .tailscale)
            }
            .padding(16)
            .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 16))
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [.blue, .teal],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 24))
    }

    private var headlineStatus: String {
        switch monitor.currentState {
        case .checking: return "正在检测连接…"
        case .online(let ms): return "在线 · 延迟 \(ms)ms"
        case .offline:
            return monitor.anyOnline ? "当前线路断开，正在切换…" : "连不上 NAS"
        }
    }

    private func statusRow(name: String, host: String,
                           state: Reachability, isCurrent: Bool) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(color(for: state))
                .frame(width: 16, height: 16)
                .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 1))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name)
                        .font(.headline)
                        .foregroundStyle(.white)
                    if isCurrent {
                        Text("使用中")
                            .font(.caption.bold())
                            .foregroundStyle(.blue)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(.white, in: Capsule())
                    }
                }
                Text("\(host):\(settings.port)")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.85))
            }
            Spacer()
            Text(label(for: state))
                .font(.title3.bold())
                .foregroundStyle(.white)
        }
    }

    private func color(for state: Reachability) -> Color {
        switch state {
        case .checking: return .gray
        case .online: return .green
        case .offline: return .red
        }
    }

    private func label(for state: Reachability) -> String {
        switch state {
        case .checking: return "检测中…"
        case .online(let ms): return "\(ms)ms"
        case .offline: return "连不上"
        }
    }

    // MARK: 打开 DSM + 快捷入口

    private var openDSMButton: some View {
        Button {
            open(title: "DSM", path: "/",
                 mode: settings.mobileView ? .mobile : .desktopFit)
        } label: {
            Label(settings.mobileView ? "打开 DSM（移动版）" : "打开 DSM（桌面版）",
                  systemImage: "server.rack")
                .font(.title3.bold())
                .frame(maxWidth: .infinity)
                .frame(height: 60)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
    }

    private var quickGrid: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("快捷入口")
                .font(.title3.bold())
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                      spacing: 12) {
                ForEach(QuickEntry.all) { entry in
                    Button {
                        if let tab = entry.tabIndex {
                            selection = tab
                        } else {
                            open(title: entry.title, path: entry.path, mode: entry.mode)
                        }
                    } label: {
                        VStack(spacing: 10) {
                            Image(systemName: entry.icon)
                                .font(.system(size: 30, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 64, height: 64)
                                .background(entry.tint, in: Circle())
                            Text(entry.title)
                                .font(.title3.bold())
                                .foregroundStyle(.primary)
                            Text(entry.subtitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                    }
                    .buttonStyle(.plain)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 20))
                }
            }
        }
    }

    /// 手动指定线路入口（一般不用，App 会自动选通的）。
    private var routeButtons: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("手动选线路")
                .font(.title3.bold())
            HStack(spacing: 12) {
                Button {
                    monitor.forceRoute(.lan)
                    open(title: "DSM（局域网）", path: "/",
                         mode: settings.mobileView ? .mobile : .desktopFit)
                } label: {
                    Label("局域网", systemImage: "house.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                }
                Button {
                    monitor.forceRoute(.tailscale)
                    open(title: "DSM（Tailscale）", path: "/",
                         mode: settings.mobileView ? .mobile : .desktopFit)
                } label: {
                    Label("Tailscale", systemImage: "globe")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
    }

    private func open(title: String, path: String, mode: WebMode) {
        guard let urls = monitor.urls(path: path) else { return }
        openPage = OpenPage(title: title, primary: urls.primary,
                            fallback: urls.fallback, mode: mode)
    }
}

// MARK: - 设置

struct SettingsView: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var monitor: ConnectionMonitor
    @State private var lanHost = ""
    @State private var tailscaleHost = ""
    @State private var port = ""
    @State private var saved = false

    var body: some View {
        NavigationStack {
            Form {
                Section("连接状态") {
                    LabeledContent("当前线路", value: monitor.route.title)
                    LabeledContent("局域网", value: text(for: monitor.lanState))
                    LabeledContent("Tailscale", value: text(for: monitor.tsState))
                    Button("立即重新检测") {
                        Task { await monitor.refresh() }
                    }
                    .font(.headline)
                }

                Section("NAS 地址") {
                    LabeledContent("局域网 IP") {
                        TextField("192.168.31.17", text: $lanHost)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.decimalPad)
                            .autocorrectionDisabled()
                    }
                    LabeledContent("Tailscale IP") {
                        TextField("100.100.92.21", text: $tailscaleHost)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.decimalPad)
                            .autocorrectionDisabled()
                    }
                    LabeledContent("端口") {
                        TextField("5000", text: $port)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numberPad)
                    }
                    Button(saved ? "已保存" : "保存地址") { save() }
                        .font(.headline)
                    Button("恢复默认地址") {
                        settings.resetDefaults()
                        loadFromSettings()
                        Task { await monitor.refresh() }
                    }
                }

                Section {
                    Toggle("DSM 首页用移动版", isOn: $settings.mobileView)
                        .font(.headline)
                } footer: {
                    Text("移动版适配手机、大字好点；关掉则打开桌面版并缩放适配。文件、套件中心、控制面板只有桌面版，会自动缩放适配手机宽度。")
                }

                Section {
                    Text("App 会自动选通的地址：家里走局域网，在外走 Tailscale；断线自动重试并切备用地址。登录状态会保留，登录时请勾上「保持登录状态」。在外面连不上时，先打开 Tailscale。")
                        .foregroundStyle(.secondary)
                } header: {
                    Text("说明")
                }
            }
            .navigationTitle("设置")
            .onAppear { loadFromSettings() }
        }
    }

    private func text(for state: Reachability) -> String {
        switch state {
        case .checking: return "检测中…"
        case .online(let ms): return "在线 \(ms)ms"
        case .offline: return "连不上"
        }
    }

    private func loadFromSettings() {
        lanHost = settings.lanHost
        tailscaleHost = settings.tailscaleHost
        port = settings.port
        saved = false
    }

    private func save() {
        settings.lanHost = lanHost.trimmingCharacters(in: .whitespaces)
        settings.tailscaleHost = tailscaleHost.trimmingCharacters(in: .whitespaces)
        settings.port = port.trimmingCharacters(in: .whitespaces)
        saved = true
        Task { await monitor.refresh() }
    }
}
