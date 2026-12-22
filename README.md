# NAS管家

大哥的群晖 DS920 管理 App（iPhone，SwiftUI）。Tailscale 地址套壳 DSM，外加原生 UI，不跳 Safari。

## 功能

- 首页状态卡：局域网 `192.168.31.17:5000` 与 Tailscale `100.100.92.21:5000` 双地址测通，显示在线/连不上和延迟
- 一键打开 DSM：WKWebView 内嵌，优先走通的地址；另有局域网/Tailscale 两个备用入口按钮
- 快捷入口：文件（File Station）、照片（Synology Photos）、套件中心、控制面板，内嵌打开
- 内嵌浏览器带后退/前进/刷新，保留 DSM 登录状态；连不上明确提示先开 Tailscale
- 设置页可改局域网 IP、Tailscale IP、端口，存 UserDefaults

## 编译

照 GitHubFeed 模板：推到 GitHub 后 Actions 跑 `.github/workflows/build-ipa.yml`，
XcodeGen 生成工程，未签名打包 `NASManager-unsigned.ipa`，ESign 签名安装（免费证书 7 天重签）。

注意：DSM 是 http 明文，workflow 里已注入 `NSAllowsArbitraryLoads` 和本地网络权限说明；
首次打开局域网入口时系统会弹本地网络权限，要点允许。
