# NAS管家

大哥的群晖 DS920 管理 App（iPhone，SwiftUI）。原生手机界面 + 内嵌 DSM，不跳 Safari。

## 界面

- 底部 Tab：首页 / 文件 / 照片 / 设置，中文大字大按钮
- 首页：渐变大状态卡（在线/延迟、当前线路）、打开 DSM 大按钮、快捷入口大格子
  （文件、照片、套件中心、控制面板）、手动选线路
- 文件 / 照片 Tab 内嵌打开，带后退/前进/首页/缩放控制条

## 手机适配

- DSM 靠浏览器 UA 识别手机：App 用完整 iPhone Safari UA 打开 DSM 首页，
  触发 DSM 移动版（大字、适配手机宽度），设置里可切回桌面版
- 文件（File Station）、套件中心、控制面板在 DSM 移动版里没有，
  用桌面 UA 打开并注入 viewport 脚本按 760px 宽排版、整体缩放适配手机，
  可双指放大或用底部缩放按钮；注入脚本同时放大输入框字体防自动缩放
- 照片（Synology Photos `/photo/`）本身响应式，移动 UA 打开

## 畅连

- 双地址测通：局域网 `192.168.31.17:5000`、Tailscale `100.100.92.21:5000`
- 自动选线：启动时局域网通走局域网，在外走 Tailscale；运行中当前线路
  还通就不切换（换地址会让 DSM 重新登录），断了自动切备用
- 每 45 秒复测 + 回到前台复测；网页加载失败/超时（15 秒）自动退避重试，
  仍不行自动切备用地址同路径打开，并有橙色横幅提示
- 共用持久化 Cookie 存储保持 DSM 登录状态；登录页自动勾「保持登录状态」

## 设置

设置 Tab 可改局域网 IP、Tailscale IP、端口（点「保存地址」生效），
可恢复默认、可开关 DSM 移动版。

## 编译

照 GitHubFeed 模板：推到 GitHub 后 Actions 跑 `.github/workflows/build-ipa.yml`，
XcodeGen 生成工程，未签名打包 `NASManager-unsigned.ipa`，ESign 签名安装（免费证书 7 天重签）。

注意：DSM 是 http 明文，workflow 里已注入 `NSAllowsArbitraryLoads` 和本地网络权限说明；
首次打开局域网入口时系统会弹本地网络权限，要点允许。

<!-- build v2 -->
