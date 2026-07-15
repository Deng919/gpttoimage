# gpttoimage

在 Windows 上把 [`chatgpt-bridge`](https://github.com/l0z4n0-a1/chatgpt-bridge) 安装为 Codex MCP 服务。安装完成并重启 Codex 后，可以在对话中调用：

- `generate_image`：使用 ChatGPT 订阅生成图片并保存为 PNG。
- `chat`：通过 ChatGPT 订阅发送文字、图片或文本附件。
- `health`：检查 OAuth 和上游连接状态。

本仓库是非官方的 Windows 安装封装，不包含上游源码，不会复制或输出 OAuth token，也不会启动端口、Windows 服务或计划任务。

## 前置条件

- Windows PowerShell 5.1 或更高版本。
- Node.js 22 或更高版本，并带有 `npm.cmd`。
- 已安装并登录 Codex；默认认证文件为 `%USERPROFILE%\.codex\auth.json`。
- ChatGPT 账户具备相应功能和可用额度。

检查环境：

```powershell
node --version
Get-Command node.exe
Get-Command npm.cmd
Test-Path "$env:USERPROFILE\.codex\auth.json"
```

> 在某些 Windows 环境中直接运行 `npm` 会命中被执行策略阻止的 `npm.ps1`。本项目会显式使用 `npm.cmd`，不需要修改系统执行策略。

## 安装

```powershell
git clone https://github.com/Deng919/gpttoimage.git
Set-Location .\gpttoimage
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

默认安装固定版本 `chatgpt-bridge@0.3.0` 到：

```text
%LOCALAPPDATA%\gpttoimage\chatgpt-bridge
```

安装器会：

1. 检查 Node.js、npm 和 Codex OAuth 文件。
2. 使用 `npm install --save-exact` 安装固定版本。
3. 备份 `%USERPROFILE%\.codex\config.toml`。
4. 写入带有明确起止标记的 `chatgpt_bridge` MCP 配置。
5. 运行上游 `doctor` 和真实 MCP `initialize` / `tools/list` 握手。

先预览、不写文件：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -WhatIf
```

自定义位置：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 `
  -InstallDir "D:\Apps\gpttoimage\chatgpt-bridge" `
  -CodexHome "$env:USERPROFILE\.codex"
```

`-NodePath`、`-NpmPath` 和 `-SkipDoctor` 是诊断或自动化用的高级参数。日常安装不建议跳过 `doctor`。

## 验证和使用

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\verify.ps1
```

验证通过后，完全退出并重新启动 Codex，然后在新对话中输入：

```text
先调用 chatgpt_bridge 的 health；如果正常，再生成一张 1536x1024 的电影感雨夜重庆街景，保存到 D:\Images\chongqing.png。
```

更完整的参数见 [MCP API 文档](docs/API.md)，可复制提示词见 [示例](examples/prompts.md)。

## 更新

项目固定上游版本，更新仓库后重新运行安装器即可幂等升级或修复配置：

```powershell
git pull --ff-only
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

重复安装只会替换本项目的一个管理块，不会重复追加。

## 卸载

只移除 Codex MCP 配置，保留安装文件：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1
```

同时删除安装目录：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1 -RemoveFiles
```

卸载器只移除以下标记之间的内容，并在修改前备份配置：

```toml
# >>> gpttoimage managed block >>>
[mcp_servers.chatgpt_bridge]
# ...
# <<< gpttoimage managed block <<<
```

## 安全与限制

- 安装器只检查 `auth.json` 是否存在；token 的读取和刷新由固定版本的上游程序处理。
- 不要提交、复制或公开 `auth.json`、配置备份和生成图片中的敏感内容。
- 该方式依赖 ChatGPT OAuth 和上游行为，可能受到订阅范围、速率限制、地区、账户状态或服务变更影响。
- 本项目不代表 OpenAI，也不保证网页订阅功能可以永久通过第三方桥接方式使用。
- 遇到安装、认证、限流或回滚问题，请查看 [故障排查](docs/TROUBLESHOOTING.md)。

## 上游与许可证

本项目脚本使用 [MIT License](LICENSE)。`chatgpt-bridge` 是 João Gabriel Lozano 维护的独立上游项目，其代码、许可证和责任边界归上游仓库所有：<https://github.com/l0z4n0-a1/chatgpt-bridge>。
