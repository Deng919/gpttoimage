# Windows 故障排查

所有命令默认在 `gpttoimage` 仓库根目录运行。

## 先运行自动验证

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\verify.ps1
```

它只读检查 Node.js、固定版本清单、Bridge CLI、Codex 管理块、上游 `doctor` 和 MCP 工具列表，不会修改配置。

## Node.js 或 npm 找不到

`chatgpt-bridge@0.3.0` 要求 Node.js 22 或更高版本：

```powershell
node --version
Get-Command node.exe
Get-Command npm.cmd
```

如果 `npm` 报“禁止运行 npm.ps1”，不要全局放宽执行策略。安装器本身使用 `npm.cmd`；手工检查时也使用：

```powershell
npm.cmd --version
```

## PowerShell 执行策略阻止脚本

本项目不修改系统或用户执行策略。仅为当前进程绕过：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

## OAuth 文件不存在或过期

检查默认位置：

```powershell
Test-Path "$env:USERPROFILE\.codex\auth.json"
```

若不存在或 `health` 返回认证错误，重新进行 Codex 登录。上游建议的交互式命令是：

```powershell
npx.cmd '@openai/codex' login
```

登录会打开浏览器。不要把 `auth.json` 内容粘贴到 Issue、日志或聊天中。

## 手工运行 doctor

默认安装位置：

```powershell
$install = "$env:LOCALAPPDATA\gpttoimage\chatgpt-bridge"
$node = (Get-Command node.exe).Source
& $node "$install\node_modules\chatgpt-bridge\dist\cli.js" doctor
```

自定义 `CodexHome` 时，先为当前进程设置：

```powershell
$env:CODEX_HOME = "D:\Path\To\codex-home"
```

## Codex 中没有出现工具

1. 运行 `verify.ps1`，确认输出包含 `chat`、`generate_image` 和 `health`。
2. 完全退出所有 Codex 窗口后重新打开；只新建对话通常不等于重载 MCP 配置。
3. 检查 `%USERPROFILE%\.codex\config.toml` 中是否只有一个管理块。
4. 确认块里的 `command` 指向 `node.exe`，`args` 第一个值指向存在的 `dist\cli.js`。

安装器遇到没有标记的 `[mcp_servers.chatgpt_bridge]` 会主动停止，避免覆盖用户自己的同名服务。请先重命名或手工移除旧节，再重新安装。

## 生成超时、限流或上游错误

- 先调用 `health`，区分 OAuth 问题和上游问题。
- 等待一段时间后降低调用频率；ChatGPT 订阅仍受账户额度和速率限制。
- 高质量图片耗时更长；Codex 配置的工具超时为 300 秒。
- 确认输出目录存在写权限，并尽量使用绝对路径。
- 参考图最多 8 个；单个聊天附件最大 25 MiB、合计最大 100 MiB。

## 中文、空格和反斜杠路径

安装器会对 TOML 路径进行转义，中文和空格路径已纳入自动测试。PowerShell 参数仍应使用引号：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 `
  -InstallDir "D:\Apps\AI 相关\chatgpt-bridge"
```

在 JSON 示例中反斜杠需要写成 `\\`；在 Codex 自然语言提示里直接写 `D:\Images\result.png` 即可。

## 恢复配置备份

安装和卸载会在 `config.toml` 同目录生成：

```text
config.toml.gpttoimage-YYYYMMDD-HHMMSS-mmm.bak
```

列出最新备份：

```powershell
$codexHome = "$env:USERPROFILE\.codex"
Get-ChildItem -LiteralPath $codexHome -Filter 'config.toml.gpttoimage-*.bak' |
  Sort-Object LastWriteTime -Descending |
  Select-Object -First 5 FullName, LastWriteTime
```

确认路径后恢复：

```powershell
Copy-Item -LiteralPath "<完整备份路径>" `
  -Destination "$env:USERPROFILE\.codex\config.toml" -Force
```

恢复后重启 Codex。

## 清理或重装

只移除管理块：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1
```

移除管理块和安装文件：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1 -RemoveFiles
```

随后重新运行 `install.ps1`。不要手工删除整个 `.codex` 目录。
