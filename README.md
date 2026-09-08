# gpttoimage

`gpttoimage` 是一个非官方 Windows 适配层，使用 [`chatgpt-bridge`](https://github.com/l0z4n0-a1/chatgpt-bridge) 将 ChatGPT 订阅支持的生图和普通对话能力接入 Codex。

当前版本使用一套统一的 Cockpit 账号池：

```text
Codex → chatgpt_bridge MCP → 动态代理 → Cockpit 账号池 → chatgpt-bridge
                                  ├─ generate_image
                                  ├─ chat
                                  └─ health

PowerShell 独立包装器 ────────────────┘
```

MCP 与独立包装器共用账号目录、账号锁和 Bridge 安装。它们不会回退到 `%USERPROFILE%\.codex\auth.json`，失败时也不会静默改用其他服务。

## 主要能力

- `chatgpt_bridge.generate_image`：生成或参考图引导生成 PNG。
- `chatgpt_bridge.chat`：通过 ChatGPT 订阅执行普通对话，可附加本地文件或 URL。
- `chatgpt_bridge.health`：检查账号池中所选账号的认证加载或刷新状态。
- 每次调用重新扫描账号池并选择一个当前空闲账号。
- 同一账号跨进程串行，不同账号可以并发。
- 同一生图输出路径跨进程串行，并在持锁后再次拒绝覆盖已有文件。
- 认证刷新后进行一致性校验并安全写回原 Cockpit 文件。
- 自动聊天模型只从 Codex 的 OpenAI `models_cache.json` 中选择，不读取第三方 `*-model-catalog.json`。

## 前置条件

- Windows PowerShell 5.1。安装器、MCP Runner 和独立包装器均显式使用 `powershell.exe`。
- Node.js 22 或更高版本。
- `npm.cmd`。
- 至少一个包含有效 Cockpit 账号数组的 UTF-8 `.txt` 或 `.json` 文件。
- 账号本身具备对应的 ChatGPT 功能与可用额度。

默认账号目录：

```text
D:\CodexTools\codexID
```

安装器只扫描该目录第一层的 `*.txt` 和 `*.json`，不会递归子目录。不要把账号文件、Token、邮箱、账号 ID 或临时认证内容提交到 Git。

## 安装

```powershell
git clone https://github.com/Deng919/gpttoimage.git
Set-Location .\gpttoimage
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

默认位置：

| 内容 | 路径 |
| --- | --- |
| Bridge 与 MCP 代理 | `%LOCALAPPDATA%\gpttoimage\chatgpt-bridge` |
| 账号池运行脚本 | `D:\CodexTools\gpttoimage-session` |
| Cockpit 账号目录 | `D:\CodexTools\codexID` |
| 按账号隔离的临时认证 | `%LOCALAPPDATA%\gpttoimage\session-runtime` |
| Codex MCP 配置 | `%USERPROFILE%\.codex\config.toml` |

安装器会：

1. 安装固定版本 `chatgpt-bridge@0.3.0`。
2. 安装 MCP 动态代理和账号池运行脚本。
3. 扫描并校验账号池，不发起真实生图或对话。
4. 备份并幂等更新 Codex 的 `chatgpt_bridge` MCP 管理块。
5. 验证 MCP 初始化及 `generate_image`、`chat`、`health` 工具列表。

仅预览目标，不写入任何文件：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -WhatIf
```

自定义路径：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 `
  -InstallDir "D:\Apps\gpttoimage\chatgpt-bridge" `
  -PoolInstallDir "D:\Dev\gpttoimage-runtime" `
  -AccountDirectory "D:\Private\codexID" `
  -CodexHome "$env:USERPROFILE\.codex"
```

安装或更新 MCP 配置后，必须完全退出并重新启动 Codex。

卸载器只移除 Codex 管理块；加 `-RemoveFiles` 时还会删除 Bridge 安装目录。为避免误删独立包装器或账号数据，它不会删除账号池运行脚本、`codexID` 账号目录和 session runtime：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1 -RemoveFiles
```

只安装或更新独立包装器及 Agent 说明，不修改 MCP 配置：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install-cockpit-wrapper.ps1
```

## MCP 调用

### 生图

`generate_image` 必须提供：

- `prompt`：图片描述。
- `out`：新 PNG 文件的绝对路径；拒绝覆盖已有文件。

可选参数：`size`、`quality`、`references`。尺寸支持 `1024x1024`、`1024x1536`、`1536x1024` 和 `auto`；参考输入最多 8 个。

```json
{
  "prompt": "晨光窗台上的橘猫，柔和电影光，无文字无水印",
  "out": "D:\\Downloads\\generated-images\\orange-cat.png",
  "size": "1024x1024",
  "quality": "low",
  "references": []
}
```

### 对话

```json
{
  "prompt": "用三点概括这份说明",
  "system": "回答简洁",
  "attachments": []
}
```

通常省略 `model`。代理会在每次调用时重新读取 `CODEX_HOME\models_cache.json`，筛选 OpenAI 文本模型并按优先级尝试。只有上游明确返回“该模型不支持当前 ChatGPT 账号”时才换下一个模型；认证、额度、限流和普通错误不会触发模型重试。

若明确传入 `model`，代理会原样使用且不会替换。当前版本不会按照模型权限、订阅等级或剩余额度预先匹配账号。

### 健康检查

```json
{}
```

`health` 从账号池选择一个账号，检查认证加载和必要的刷新。它会将认证来源标记为 `codexID_account_pool`，不会返回 Token 或源文件路径，也不能证明生图额度仍然可用。

## 独立包装器

生图：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File D:\CodexTools\gpttoimage-session\generate-current-account.ps1 `
  -Prompt "电影感雨夜重庆街景，无文字无水印" `
  -Out D:\Downloads\generated-images\chongqing.png `
  -Quality low
```

对话包装器接受一个绝对 JSON 请求文件，结构为 `messages` 数组和可选 `model`：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File D:\CodexTools\gpttoimage-session\chat-current-account.ps1 `
  -RequestPath D:\Downloads\gpttoimage-chat-request.json
```

包装器默认等待空闲账号最多 600 秒。自动模式首次失败后最多换一个不同账号重试一次；账号池只有一个有效账号时不会等待不存在的第二候选。同时指定 `-AccountFile` 和 `-AccountIndex` 时固定账号且不换号。

## 验证

验证安装、配置、账号池文件和 MCP 握手：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\verify.ps1
```

只扫描账号池，不发起上游请求：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File D:\CodexTools\gpttoimage-session\generate-current-account.ps1 `
  -Prompt "dry-run" `
  -Out D:\Downloads\gpttoimage-dry-run.png `
  -DryRun
```

运行仓库测试：

```powershell
npm test
```

## 账号选择边界

账号池会跳过无效文件和无效条目，按内部账号身份去重，随机化候选顺序并选择能够获得锁的账号。当前不具备以下能力：

- 按模型权限或任务类型预选账号。
- 查询或比较账号的实时剩余额度。
- 按订阅等级设置长期优先级。
- 对失败账号实施持久冷却或熔断。

因此“自动选择”表示自动选择一个格式有效且当前空闲的账号，并不保证该账号在线可用或拥有指定模型。

## 文档

- [架构说明](docs/ARCHITECTURE.md)
- [调用接口](docs/API.md)
- [Windows 故障排查](docs/TROUBLESHOOTING.md)
- [安全策略](SECURITY.md)
- [可复制提示词](examples/prompts.md)

## 安全与限制

- 本项目不需要读取 Codex 的 `%USERPROFILE%\.codex\auth.json`。
- Cockpit 导出、运行时认证、配置备份和真实认证内容不得提交到 Git、日志、搜索请求、聊天或 Issue。
- 此方案依赖 ChatGPT OAuth 和非官方上游行为，可能受到订阅范围、速率限制、地区、账号状态或服务变更影响。
- 本项目不代表 OpenAI，也不保证网页或桌面订阅能力可以永久通过第三方 Bridge 使用。

本项目脚本使用 [MIT License](LICENSE)。`chatgpt-bridge` 是 João Gabriel Lozano 维护的独立上游项目，其代码、许可证和责任边界归上游仓库所有。
