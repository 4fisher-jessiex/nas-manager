import Foundation

/// NAS 地址设置，存 UserDefaults，重启不丢。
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

    init() {
        let d = UserDefaults.standard
        lanHost = d.string(forKey: "lanHost") ?? "192.168.31.17"
        tailscaleHost = d.string(forKey: "tailscaleHost") ?? "100.100.92.21"
        port = d.string(forKey: "port") ?? "5000"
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
    }
}

enum Reachability {
    case checking
    case online(ms: Int)
    case offline
}

/// 对 NAS 发一个轻量请求测通：只要有 HTTP 响应就算在线（DSM 首页会返回页面/跳转）。
func probe(_ url: URL) async -> Reachability {
    var req = URLRequest(url: url)
    req.httpMethod = "GET"
    req.timeoutInterval = 5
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

/// DSM 快捷入口。launchApp 参数让 DSM 登录后直接打开对应应用；
/// 若参数对不上，DSM 会退回桌面，不会报错。
struct QuickEntry: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String
    let icon: String
    let path: String   // 拼在 baseURL 后面

    static let all: [QuickEntry] = [
        QuickEntry(title: "文件", subtitle: "File Station",
                   icon: "folder.fill",
                   path: "/?launchApp=SYNO.SDS.App.FileStation3.Instance"),
        QuickEntry(title: "照片", subtitle: "Synology Photos",
                   icon: "photo.on.rectangle.angled",
                   path: "/photo/"),
        QuickEntry(title: "套件中心", subtitle: "装/更新应用",
                   icon: "shippingbox.fill",
                   path: "/?launchApp=SYNO.SDS.PkgManApp.Instance"),
        QuickEntry(title: "控制面板", subtitle: "网络/用户/设置",
                   icon: "gearshape.fill",
                   path: "/?launchApp=SYNO.SDS.AdminCenter.Application"),
    ]
}
