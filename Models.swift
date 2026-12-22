import Foundation
import SwiftUI

// MARK: - 设置（存 UserDefaults，重启不丢）

final class SettingsStore: ObservableObject {
    @Published var lanHost: String {
        didSet { UserDefaults.standard.set(lanHost, forKey: "lanHost") }
    }
    @Published var tailscaleHost: String {
        didSet { UserDefaults.standard.set(tailscaleHost, forKey: "tailscaleHost") }
    }
    @Published var port: String {
        didSet { UserDefaults.standard.set(port, forKey: "port") }
    }
    /// DSM 首页优先用移动版界面（靠手机 UA 触发 DSM mobile）。
    @Published var mobileView: Bool {
        didSet { UserDefaults.standard.set(mobileView, forKey: "mobileView") }
    }
    /// 上次成功使用的线路，重启后优先沿用，避免反复换地址、反复登录。
    @Published var lastRoute: String {
        didSet { UserDefaults.standard.set(lastRoute, forKey: "lastRoute") }
    }

    init() {
        let d = UserDefaults.standard
        lanHost = d.string(forKey: "lanHost") ?? "192.168.31.17"
        tailscaleHost = d.string(forKey: "tailscaleHost") ?? "100.100.92.21"
        port = d.string(forKey: "port") ?? "5000"
        mobileView = d.object(forKey: "mobileView") as? Bool ?? true
        lastRoute = d.string(forKey: "lastRoute") ?? ""
    }

    var portInt: Int { Int(port) ?? 5000 }

    func baseURL(host: String) -> URL? {
        let h = host.trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty else { return nil }
        return URL(string: "http://\(h):\(portInt)")
    }

    var lanURL: URL? { baseURL(host: lanHost) }
    var tailscaleURL: URL? { baseURL(host: tailscaleHost) }

    func resetDefaults() {
        lanHost = "192.168.31.17"
        tailscaleHost = "100.100.92.21"
        port = "5000"
        mobileView = true
    }
}

// MARK: - 线路与测通

enum Route: String {
    case lan
    case tailscale

    var title: String { self == .lan ? "局域网" : "Tailscale" }
    var other: Route { self == .lan ? .tailscale : .lan }
}

enum Reachability: Equatable {
    case checking
    case online(ms: Int)
    case offline

    var isOnline: Bool { if case .online = self { return true }; return false }
}

/// 对 NAS 发轻量请求测通：有 HTTP 响应就算在线。
func probe(_ url: URL) async -> Reachability {
    var req = URLRequest(url: url)
    req.httpMethod = "GET"
    req.timeoutInterval = 4
    req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    let start = Date()
    do {
        let (_, response) = try await URLSession.shared.data(for: req)
        if response is HTTPURLResponse {
            return .online(ms: Int(Date().timeIntervalSince(start) * 1000))
        }
        return .offline
    } catch {
        return .offline
    }
}

/// 连接管家：双地址持续测通，自动选通的线路，断线自动切备用。
///
/// 选线规则（兼顾畅连与保持登录）：
/// - 每次启动首次检测：局域网通就走局域网（家里最快），否则走 Tailscale。
/// - 运行中当前线路还通就不切换，避免换地址导致 DSM 重新登录；
///   当前线路断了、备用通，立刻切备用。
/// - 两条都断时保持当前线路，等恢复后自动接上。
@MainActor
final class ConnectionMonitor: ObservableObject {
    @Published private(set) var lanState: Reachability = .checking
    @Published private(set) var tsState: Reachability = .checking
    @Published private(set) var route: Route
    @Published private(set) var lastChecked: Date?

    private let settings: SettingsStore
    private var hasCheckedOnce = false
    private var isRefreshing = false

    init(settings: SettingsStore) {
        self.settings = settings
        // 沿用上次线路；没记录时先假设 Tailscale（在外也能通），首次检测再纠正。
        route = Route(rawValue: settings.lastRoute) ?? .tailscale
    }

    func state(for route: Route) -> Reachability {
        route == .lan ? lanState : tsState
    }

    var currentState: Reachability { state(for: route) }
    var bothOffline: Bool { lanState == .offline && tsState == .offline }
    var anyOnline: Bool { lanState.isOnline || tsState.isOnline }

    func baseURL(for route: Route) -> URL? {
        route == .lan ? settings.lanURL : settings.tailscaleURL
    }

    var currentBase: URL? { baseURL(for: route) ?? baseURL(for: route.other) }
    var fallbackBase: URL? { baseURL(for: route.other) }

    /// 拼出某入口的主地址 + 备用地址（同路径、换主机），供网页自动故障切换。
    func urls(path: String) -> (primary: URL, fallback: URL?)? {
        guard let base = currentBase,
              let primary = URL(string: base.absoluteString + path) else { return nil }
        var fallback: URL?
        if let fb = fallbackBase {
            fallback = URL(string: fb.absoluteString + path)
        }
        return (primary, fallback)
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let lanURL = settings.lanURL
        let tsURL = settings.tailscaleURL
        async let lan: Reachability = {
            guard let lanURL else { return .offline }
            return await probe(lanURL)
        }()
        async let ts: Reachability = {
            guard let tsURL else { return .offline }
            return await probe(tsURL)
        }()
        lanState = await lan
        tsState = await ts
        lastChecked = Date()

        if !hasCheckedOnce {
            // 启动首次：局域网优先。
            hasCheckedOnce = true
            if lanState.isOnline {
                setRoute(.lan)
            } else if tsState.isOnline {
                setRoute(.tailscale)
            }
            return
        }
        // 运行中：当前断了才切备用，通着就不动（保登录状态）。
        if !state(for: route).isOnline, state(for: route.other).isOnline {
            setRoute(route.other)
        }
    }

    /// 用户在首页手动点某条线路入口时调用。
    func forceRoute(_ newRoute: Route) {
        hasCheckedOnce = true
        setRoute(newRoute)
    }

    private func setRoute(_ newRoute: Route) {
        guard route != newRoute else {
            settings.lastRoute = newRoute.rawValue
            return
        }
        route = newRoute
        settings.lastRoute = newRoute.rawValue
    }
}

// MARK: - 快捷入口

/// 网页打开方式：mobile 走 DSM 移动版；desktopFit 走桌面版但缩放适配手机宽度
/// （File Station、套件中心、控制面板在 DSM 移动版里没有，只能桌面版适配）。
enum WebMode {
    case mobile
    case desktopFit
}

struct QuickEntry: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String
    let icon: String
    let tint: Color
    let path: String
    let mode: WebMode
    /// 非空表示点按切换到底部 Tab，而不是弹窗打开。
    let tabIndex: Int?

    static let all: [QuickEntry] = [
        QuickEntry(title: "文件", subtitle: "File Station",
                   icon: "folder.fill", tint: .blue,
                   path: "/?launchApp=SYNO.SDS.App.FileStation3.Instance",
                   mode: .desktopFit, tabIndex: 1),
        QuickEntry(title: "照片", subtitle: "Synology Photos",
                   icon: "photo.on.rectangle.angled", tint: .pink,
                   path: "/photo/",
                   mode: .mobile, tabIndex: 2),
        QuickEntry(title: "套件中心", subtitle: "装 / 更新应用",
                   icon: "shippingbox.fill", tint: .orange,
                   path: "/?launchApp=SYNO.SDS.PkgManApp.Instance",
                   mode: .desktopFit, tabIndex: nil),
        QuickEntry(title: "控制面板", subtitle: "网络 / 用户 / 设置",
                   icon: "gearshape.fill", tint: .gray,
                   path: "/?launchApp=SYNO.SDS.AdminCenter.Application",
                   mode: .desktopFit, tabIndex: nil),
    ]
}
