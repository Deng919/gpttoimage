# gpttoimage

`gpttoimage` 是非官方 Windows 封装，用 [`chatgpt-bridge`](https://github.com/l0z4n0-a1/chatgpt-bridge) 把 ChatGPT 订阅能力接入 Codex。本项目提供两条**独立调用路线**：

1. **Codex MCP 路线**：在对话中调用 `chatgpt_bridge.generate_image`、`chat` 和 `health`。
2. **Cockpit 账号池路线**：执行 PowerShell 包装器，每次扫描本地 Cockpit TXT/JSON 池并选择一个空闲账号。

两条路线可以指向同一个 Bridge CLI，但不会共享入口或认证选择逻辑。完整边界见 [架构说明](docs/ARCHITECTURE.md)。

## 先选择路线

| 你的需求 | 应使用的路线 | 调用入口 | 账号来源 | 检查命令 | 是否需要重启 Codex |
| --- | --- | --- | --- | --- | --- |
| 使用本地 Cockpit 账号池生图 | Cockpit 账号池 | `generate-current-account.ps1` | `D:\CodexTools\codexID\*.txt`、`*.json` | 包装器 `-DryRun` | 增删账号后不需要 |
| 调用 `chat` 或 `health` | Codex MCP | `chatgpt_bridge.chat` / `health` | `%USERPROFILE%\.codex\auth.json` | `verify.ps1` | MCP 配置变化后需要 |
| 用户明确要求 `chatgpt_bridge.generate_image` | Codex MCP | `chatgpt_bridge.generate_image` | `%USERPROFILE%\.codex\auth.json` | `verify.ps1` | MCP 配置变化后需要 |
| 只说“用本地 ChatGPT 订阅生图”，且已安装 Cockpit Agent 规则 | Cockpit 账号池 | `generate-current-account.ps1` | 当前账号池 | 包装器 `-DryRun` | 不需要 |

关键规则：

- 用户明确指定路线时，以用户选择为准。
- Cockpit 路线只能执行公开的“一次换号重试”契约；最终失败时不得继续改用 MCP、更多账号或其他生图服务。
- MCP 路线失败时，也不得静默改用 Cockpit。
- 调用 `chatgpt_bridge.chat` 时通常不要传 `model`；本项目代理会在每次调用时从当前 Codex 模型目录动态选择。用户明确指定模型时必须原样传递，不能自行换模型重试。
- `verify.ps1` **只读验证 MCP**；它不修复配置，也不检查 Cockpit 包装器。
- Cockpit 的 `-DryRun` **只校验参数与账号文件**；它不调用上游，不是端到端连通性测试。

## 前置条件

两条路线都需要：

- Windows PowerShell 5.1 或更高版本。
- Node.js 22 或更高版本。
- ChatGPT 账户具备相应功能和可用额度。

MCP 安装还需要 `npm.cmd` 和已登录 Codex 的 `%USERPROFILE%\.codex\auth.json`。Cockpit 路线还需要账号目录中至少一个包含有效账号的 Cockpit JSON 数组 TXT 或 JSON 文件。

```powershell
node --version
Get-Command node.exe
Get-Command npm.cmd
```

> 某些 Windows 环境会阻止 `npm.ps1`。本项目显式使用 `npm.cmd`，不需要放宽全局执行策略。

## 路线 A：安装 Codex MCP

```powershell
git clone https://github.com/Deng919/gpttoimage.git
Set-Location .\gpttoimage
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

`install.ps1` 默认把固定版本 `chatgpt-bridge@0.3.0` 安装到：

```text
%LOCALAPPDATA%\gpttoimage\chatgpt-bridge
```

它会检查环境、安装固定版本、复制本项目的动态 MCP 代理、备份 `%USERPROFILE%\.codex\config.toml`、写入 `chatgpt_bridge` MCP 管理块，并执行 `doctor` 与经代理的真实 MCP 握手。代理只为省略 `model` 的 `chat` 动态选型；`generate_image`、`health` 和显式模型调用保持原路透传。

只预览目标、不写文件：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -WhatIf
```

自定义安装目录：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 `
  -InstallDir "D:\Apps\gpttoimage\chatgpt-bridge" `
  -CodexHome "$env:USERPROFILE\.codex"
```

安装或修改 MCP 配置后，必须完全退出并重启 Codex。

## 路线 B：安装 Cockpit 账号池包装器

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install-cockpit-wrapper.ps1 -WhatIf
powershell -NoProfile -ExecutionPolicy Bypass -File .\install-cockpit-wrapper.ps1
```

默认入口：

```text
D:\CodexTools\gpttoimage-session\generate-current-account.ps1
```

默认账号目录：

```text
D:\CodexTools\codexID\*.txt
D:\CodexTools\codexID\*.json
```

包装器只扫描目录第一层的 `*.txt` 和 `*.json`，不递归子目录，也不按文件名分配优先级。每个受支持文件必须是 UTF-8 Cockpit JSON 数组，可以包含零个、一个或多个账号对象。格式错误的文件和无效数组项会被跳过；只要池中仍有有效账号就可继续。账号必须具有非空的 `id_token`、`access_token`、`refresh_token`、`account_id` 和 `last_refresh` 字段，但包装器不会打印字段值。

安装器还会备份并幂等更新 `%USERPROFILE%\.codex\AGENTS.md` 的专用管理块，明确把“本地订阅生图”路由到账号池包装器。它不会删除其他 Agent 指令。

只读校验账号文件与参数：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File D:\CodexTools\gpttoimage-session\generate-current-account.ps1 `
  -Prompt "dry-run" `
  -Out D:\Downloads\gpttoimage-tests\dry-run.png `
  -DryRun
```

实际生图：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File D:\CodexTools\gpttoimage-session\generate-current-account.ps1 `
  -Prompt "电影感雨夜重庆街景，湿润路面反射霓虹，无文字无水印" `
  -Out D:\Downloads\gpttoimage-tests\chongqing-night.png `
  -Size 1536x1024 `
  -Quality high
```

增删或替换目录中的 TXT/JSON 后，下一次调用或等待中的下一次重扫会读取新池，无需重启 Codex。不同账号可以并行；同一账号即使重复出现在多个文件中也会串行。全部账号繁忙时默认排队 600 秒。自动模式首次失败且未产生输出文件时，会换一个账号重试一次；显式指定账号不会换号。包装器不会回退到 `%USERPROFILE%\.codex\auth.json`。

显式限制到一个文件或数组项：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File D:\CodexTools\gpttoimage-session\generate-current-account.ps1 `
  -Prompt "电影感产品摄影，无文字无水印" `
  -Out D:\Downloads\gpttoimage-tests\explicit-account.png `
  -AccountFile D:\CodexTools\codexID\accounts.txt `
  -AccountIndex 2
```

`-AccountIndex` 从 1 开始，必须与 `-AccountFile` 同时使用。旧 `-CockpitPath` 仍是 `-AccountFile` 的兼容别名。

参考图最多 8 个。多张本地参考图必须用 PowerShell 数组传入，并位于同一文件系统根目录：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -Command `
  "& 'D:\CodexTools\gpttoimage-session\generate-current-account.ps1' `
  -Prompt '结合两张参考图的主体与光影' `
  -Out 'D:\Downloads\generated-images\result.png' `
  -Reference @('D:\References\subject.png','D:\References\lighting.jpg')"
```

HTTP(S) URL 和 data URL 不受本地磁盘根目录限制。

## 验证

### 验证 MCP

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\verify.ps1
```

此命令只读验证 `install.ps1` 默认安装位置。如果 MCP 安装在其他目录，必须传入相同的 `-InstallDir`；它不会自动发现或修复另一个位置。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\verify.ps1 `
  -InstallDir "D:\Desktop\AI\chatgpt-bridge"
```

### 验证 Cockpit

使用上一节的 `-DryRun` 检查格式和参数。需要确认真实上游连通性时，执行一次明确的低质量实际生图；Cockpit 路线没有 `health` 工具。

## 更新与卸载边界

更新 MCP 安装：

```powershell
git pull --ff-only
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

只移除 MCP 管理块：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1
```

同时删除该命令所指向的 MCP 安装目录：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1 -RemoveFiles
```

`uninstall.ps1` **不会**删除 Cockpit 包装器、账号池 TXT/JSON 或 Cockpit Agent 管理块。`install.ps1` 也**不会**安装或更新 Cockpit 包装器。

## 文档入口

- [整体架构与路线选择](docs/ARCHITECTURE.md)
- [调用接口与参数](docs/API.md)
- [Windows 故障排查](docs/TROUBLESHOOTING.md)
- [安全策略](SECURITY.md)
- [可复制的 Codex 提示词](examples/prompts.md)

## 安全与限制

- 不要把 `auth.json`、Cockpit 导出、运行时认证文件、配置备份、Agent 备份或真实认证内容加入 Git、日志、搜索请求、聊天或问题报告。
- 不要要求 AI 输出、复制、概述或诊断 token、邮箱、账号 ID、session 或临时认证内容。
- 该方式依赖 ChatGPT OAuth 和上游行为，可能受到订阅范围、速率限制、地区、账户状态或服务变更影响。
- 本项目不代表 OpenAI，也不保证网页订阅能力可以永久通过第三方桥接方式使用。

## 上游与许可证

本项目脚本使用 [MIT License](LICENSE)。`chatgpt-bridge` 是 João Gabriel Lozano 维护的独立上游项目，其代码、许可证和责任边界归上游仓库所有：<https://github.com/l0z4n0-a1/chatgpt-bridge>。
