# CC Switch iPhone 伴侣应用

iOS 17 及以上。手机可以查看并切换主机上 Codex、Claude Code 和 Gemini CLI 的现有供应商。切换由 [CC Switch CLI](https://github.com/SaladDay/cc-switch-cli) 执行。请先在主机上初始化对应的编程工具，并确保 CLI 能打开你的 CC Switch 数据库。CLI 与桌面版的数据库版本可能不同，混用前请检查兼容性。

## 连接主机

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

`iPhone` 工作流在 GitHub 托管的 Linux 上验证桥接服务和 CC Switch CLI，在 macOS 上运行 iPhone 模拟器测试并构建真机应用。Actions 分别上传模拟器应用和未签名的真机应用。真机安装需要 Apple 签名，可用 Xcode 构建安装或通过 TestFlight 分发。
