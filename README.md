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

## 使用指定 Cockpit 账号生图

如果需要每次生图都使用 `D:\CodexTools\codexID\codexID.txt` 中当前选定的 Cockpit 账号，可安装动态账号包装器：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install-cockpit-wrapper.ps1 -WhatIf
powershell -NoProfile -ExecutionPolicy Bypass -File .\install-cockpit-wrapper.ps1
```

默认安装位置：

```text
D:\CodexTools\gpttoimage-session\generate-current-account.ps1
```

安装器同时会备份并更新 `%USERPROFILE%\.codex\AGENTS.md` 中自己的标记块，让 Codex 在调用本地 ChatGPT 订阅生图时优先使用该包装器。原有 Agent 内容不会被删除；重复安装不会重复追加标记块。

`codexID.txt` 必须是 Cockpit JSON 数组，并且恰好包含一个账号对象。包装器要求 `id_token`、`access_token`、`refresh_token`、`account_id` 和 `last_refresh` 字段，但不会打印这些字段的值。替换文件后，下一次调用会直接使用新账号，无需重启 Codex。

先做只读校验：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File D:\CodexTools\gpttoimage-session\generate-current-account.ps1 `
  -Prompt "dry-run" `
  -Out D:\Downloads\gpttoimage-tests\dry-run.png `
  -DryRun
```

生成图片：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File D:\CodexTools\gpttoimage-session\generate-current-account.ps1 `
  -Prompt "电影感雨夜重庆街景，湿润路面反射霓虹，无文字无水印" `
  -Out D:\Downloads\gpttoimage-tests\chongqing-night.png `
  -Size 1536x1024 `
  -Quality high
```

包装器会为每次调用创建仅当前 Windows 用户可访问的临时认证文件，结束后立即删除。如果上游轮换刷新令牌，它只会把认证字段原子写回当前 Cockpit 文件，并保留其他 Cockpit 元数据。如果用户在生图过程中替换了账号文件，包装器会跳过写回，避免覆盖新账号。

参考图最多 8 张。多张参考图必须通过 `-Reference @('a.png','b.jpg')` 形式传入；本地参考图需要位于同一磁盘根目录，例如全部在 `D:\`。URL 和 data URL 不受本地磁盘根目录限制。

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
- Cockpit 包装器不会回退到 `%USERPROFILE%\.codex\auth.json`；指定账号失效时应替换 `D:\CodexTools\codexID\codexID.txt`。
- 不要把 Cockpit 导出、运行时认证文件、Agent 备份或真实 token 加入 Git、日志、搜索请求或问题报告。
- 不要提交、复制或公开 `auth.json`、配置备份和生成图片中的敏感内容。
- 该方式依赖 ChatGPT OAuth 和上游行为，可能受到订阅范围、速率限制、地区、账户状态或服务变更影响。
- 本项目不代表 OpenAI，也不保证网页订阅功能可以永久通过第三方桥接方式使用。
- 遇到安装、认证、限流或回滚问题，请查看 [故障排查](docs/TROUBLESHOOTING.md)。

## 上游与许可证

本项目脚本使用 [MIT License](LICENSE)。`chatgpt-bridge` 是 João Gabriel Lozano 维护的独立上游项目，其代码、许可证和责任边界归上游仓库所有：<https://github.com/l0z4n0-a1/chatgpt-bridge>。
