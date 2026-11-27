# CC Switch iPhone 伴侣应用

iOS 17 及以上。`iphone-native` 是 SwiftUI 原生移植分支。iPhone 界面通过 HTTPS 和主机通信，主机继续管理 CC Switch 数据、CLI 和账号。精简连接模式可查看并切换 Codex、Claude Code 和 Gemini CLI 的现有供应商。

## 连接主机

1. 在目标主机上安装并启动这个 fork 构建的桌面版。启动进程前设置 `CC_SWITCH_MOBILE_TOKEN`，例如用 `openssl rand -hex 32` 生成随机令牌。令牌持有者可以用主机用户的权限管理 CC Switch 配置和凭据，只应分享给该主机的管理员。
2. 桌面版监听 `127.0.0.1:8766`。可用 `CC_SWITCH_MOBILE_PORT` 更改端口。用私有网络的 HTTPS 反向代理转发端口，例如 `tailscale serve --bg http://127.0.0.1:8766`，然后让 iPhone 加入同一网络。
3. 在 iPhone App 输入主机的 HTTPS 地址和连接令牌，再打开工作台。操作作用于主机的数据库、配置文件和编程工具。

在 iPhone 选择「记住此主机」即可把令牌保存到本机钥匙串，开启 App 时自动重连。可从「更多 → 连接设置」返回主机设置并清除凭据。底部「对话」使用授权中心的默认 ChatGPT 账号，支持流式文本和本机对话历史。

供应商管理支持自定义配置、导入主机配置和切换连接模式。GitHub 构建时为 18 个工具从桌面目录生成 API Key 预设。主机会话支持筛选、查看工具详情和图片、批量删除与 Markdown 导出。主机已开启正文索引时，iPhone 可以搜索消息正文。

「用量」支持按应用和日期筛选，查看每日或每小时趋势、供应商和模型统计、分页请求明细。可以手动同步主机会话用量。

在供应商页进入「路由与聚合」，可设置默认路由、添加或移除聚合成员、查看发布的模型，以及管理故障转移开关和队列。用量页的「模型定价」可管理每百万 Token 价格和各应用的计价模型来源。

「主机设置 → 路由服务」可查看服务状态和正在接管的工具，管理监听地址、端口和日志，并为各应用设置重试、超时与熔断参数。

「更多」可管理统一供应商，并同步到 Claude Code、Codex 和 Gemini CLI。「Skills」支持管理仓库和访问令牌、仓库发现、skills.sh 搜索、从主机或 ZIP 导入、检查更新及恢复备份。

「更多」也提供 MCP 服务器编辑、连接测试和重新同步，以及提示词、插件市场、项目快照、授权账号和 SQL 备份。Codex、GitHub Copilot 和 Grok 账号支持设备授权。「主机设置」提供 Codex 会话压缩以及 WebDAV 和 S3 同步。桌面功能的逐项移植在这个分支持续进行。

## 精简连接

这一路径可在无桌面环境的 macOS 或 Linux 主机使用。切换由 [CC Switch CLI](https://github.com/SaladDay/cc-switch-cli) 执行。请先初始化对应的编程工具，并确保 CLI 能打开你的 CC Switch 数据库。CLI 与桌面版的数据库版本可能不同，混用前请检查兼容性。

1. 在运行编程工具的 macOS 或 Linux 主机上，用同一个系统用户配置 CC Switch CLI。CLI 应在 PATH 中，或用 `--cli` 指定绝对路径。配置目录默认是 `~/.cc-switch`，可用 `CC_SWITCH_CONFIG_DIR` 指定。
2. 在该主机的 shell 中启动桥接服务。下列随机令牌需要填到 iPhone，重启时可从私有配置恢复同一个令牌。

   ```sh
   export CC_SWITCH_COMPANION_TOKEN="$(openssl rand -hex 32)"
   python3 ios/bridge/companion.py
   ```

3. 在目标主机上通过 HTTPS 代理转发到桥接服务的 `127.0.0.1:8765`。例如已加入 Tailscale 的目标主机可用 `tailscale serve --bg http://127.0.0.1:8765`，然后在 iPhone 上登录同一 Tailscale 网络。
4. 在 App 输入代理提供的 HTTPS 地址和令牌。地址会保存，令牌在本次连接期间保留在内存中。

桥接 API 只返回供应商名称、ID 和启用状态。主机上已经运行的 Codex、Claude Code 或 Gemini CLI 会话可能需要重启后才读取新配置。

## GitHub Actions

`iPhone` 工作流在 GitHub 托管的 Linux 上验证主机桥接并构建桌面工作台，在 macOS 上运行 iPhone 模拟器测试并构建真机应用。Actions 上传工作台测试截图、模拟器应用和未签名的真机应用。真机安装需要 Apple 签名，可用 Xcode 构建安装或通过 TestFlight 分发。

`cc-switch-workspace-linux-x64` 产物包含 Ubuntu 24.04 x64 桌面主机可执行文件。解压后在有图形会话并安装 Tauri 系统依赖的目标主机上启动。macOS 和 Windows 主机可从同一分支构建桌面版。
