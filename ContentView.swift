import SwiftUI

struct ContentView: View {
    @EnvironmentObject var settings: SettingsStore
    @State private var lanState: Reachability = .checking
    @State private var tsState: Reachability = .checking
    @State private var openPage: OpenPage?
    @State private var showSettings = false

    struct OpenPage: Identifiable {
        let id = UUID()
        let title: String
        let url: URL
    }

    /// 优先用通的地址：家里走局域网，外面走 Tailscale。
    var preferredBase: URL? {
        if case .online = lanState { return settings.lanURL }
        if case .online = tsState { return settings.tailscaleURL }
        return settings.tailscaleURL ?? settings.lanURL
    }

    var bothOffline: Bool {
        if case .offline = lanState, case .offline = tsState { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    statusCard
                    if bothOffline {
                        Label("两个地址都连不上。在外面请先打开 Tailscale；在家请确认连的是家里 WiFi。",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.headline)
                            .foregroundStyle(.orange)
                            .padding()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
                    }
                    dsmButtons
                    quickGrid
                }
                .padding()
            }
            .navigationTitle("NAS管家")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                            .font(.title3)
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button { Task { await refresh() } } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.title3)
                    }
                }
            }
            .sheet(item: $openPage) { page in
                DSMWebView(title: page.title, url: page.url)
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
                    .environmentObject(settings)
                    .onDisappear { Task { await refresh() } }
            }
            .task { await refresh() }
            .refreshable { await refresh() }
        }
    }

    // MARK: - 状态卡

    var statusCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("群晖 DS920")
                .font(.title.bold())
            statusRow(name: "家里（局域网）", host: settings.lanHost, state: lanState)
            Divider()
            statusRow(name: "外面（Tailscale）", host: settings.tailscaleHost, state: tsState)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 20))
    }

    func statusRow(name: String, host: String, state: Reachability) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(color(for: state))
                .frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.headline)
                Text("\(host):\(settings.port)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(label(for: state))
                .font(.headline)
                .foregroundStyle(color(for: state))
        }
    }

    func color(for state: Reachability) -> Color {
        switch state {
        case .checking: return .gray
        case .online: return .green
        case .offline: return .red
        }
    }

    func label(for state: Reachability) -> String {
        switch state {
        case .checking: return "检测中…"
        case .online(let ms): return "在线 \(ms)ms"
        case .offline: return "连不上"
        }
    }

    // MARK: - 打开 DSM

    var dsmButtons: some View {
        VStack(spacing: 12) {
            Button {
                if let base = preferredBase {
                    openPage = OpenPage(title: "DSM", url: base)
                }
            } label: {
                Label("打开 DSM", systemImage: "server.rack")
                    .font(.title3.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            HStack(spacing: 12) {
                Button("局域网入口") {
                    if let url = settings.lanURL {
                        openPage = OpenPage(title: "DSM（局域网）", url: url)
                    }
                }
                .frame(maxWidth: .infinity)
                Button("Tailscale 入口") {
                    if let url = settings.tailscaleURL {
                        openPage = OpenPage(title: "DSM（Tailscale）", url: url)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .font(.headline)
        }
    }

    // MARK: - 快捷入口

    var quickGrid: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("快捷入口")
                .font(.title3.bold())
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                ForEach(QuickEntry.all) { entry in
                    Button {
                        if let base = preferredBase,
                           let url = URL(string: base.absoluteString + entry.path) {
                            openPage = OpenPage(title: entry.title, url: url)
                        }
                    } label: {
                        VStack(spacing: 10) {
                            Image(systemName: entry.icon)
                                .font(.system(size: 36))
                            Text(entry.title)
                                .font(.title3.bold())
                            Text(entry.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 22)
                    }
                    .buttonStyle(.plain)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18))
                }
            }
        }
    }

    func refresh() async {
        lanState = .checking
        tsState = .checking
        async let lan: Reachability = {
            guard let url = settings.lanURL else { return .offline }
            return await probe(url)
        }()
        async let ts: Reachability = {
            guard let url = settings.tailscaleURL else { return .offline }
            return await probe(url)
        }()
        lanState = await lan
        tsState = await ts
    }
}

// MARK: - 设置

struct SettingsView: View {
    @EnvironmentObject var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("NAS 地址") {
                    LabeledContent("局域网 IP") {
                        TextField("192.168.31.17", text: $settings.lanHost)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.decimalPad)
                            .autocorrectionDisabled()
                    }
                    LabeledContent("Tailscale IP") {
                        TextField("100.100.92.21", text: $settings.tailscaleHost)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.decimalPad)
                            .autocorrectionDisabled()
                    }
                    LabeledContent("端口") {
                        TextField("5000", text: $settings.port)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numberPad)
                    }
                }
                Section {
                    Button("恢复默认地址") { settings.resetDefaults() }
                } footer: {
                    Text("改完点完成，首页会自动重新检测。在外面连不上时，先打开 Tailscale。")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
