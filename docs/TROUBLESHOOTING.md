# Windows 故障排查

## 先确认安装状态

```powershell
node --version
powershell -NoProfile -ExecutionPolicy Bypass -File .\verify.ps1
```

`verify.ps1` 只读检查 Node.js、固定 Bridge 版本、MCP 代理、账号池运行文件、Codex 管理块、账号池扫描和 MCP 工具握手。它不会修复配置，也不会发起真实生图或对话。

自定义安装路径必须与安装时一致：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\verify.ps1 `
  -InstallDir "D:\Apps\gpttoimage\chatgpt-bridge" `
  -PoolInstallDir "D:\Dev\gpttoimage-runtime" `
  -AccountDirectory "D:\Private\codexID"
```

## MCP 工具不可见

1. 运行 `verify.ps1`。
2. 检查 `%USERPROFILE%\.codex\config.toml` 中是否只有一个 `gpttoimage managed block`。
3. 确认管理块中的 Node、代理、Bridge、Pool Runner 和账号目录路径仍存在。
4. 完全退出并重新启动 Codex；只新建对话不一定重载 MCP。

不要手工粘贴账号 Token 到 MCP 配置。

## 找不到有效账号

运行只读账号池扫描：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File D:\CodexTools\gpttoimage-session\generate-current-account.ps1 `
  -Prompt "dry-run" `
  -Out D:\Downloads\gpttoimage-dry-run.png `
  -DryRun
```

检查：

- 账号目录是否存在。
- 文件扩展名是否为 `.txt` 或 `.json`。
- 文件是否位于目录第一层，而不是子目录。
- 文件是否为 UTF-8 Cockpit JSON 数组，而不是 API Key 配置或单个 JSON 对象。
- 每个账号是否包含 Bridge 所需的认证字段，且 Access Token 的账号声明一致。

不要通过修改时间戳或伪造字段修复失效认证；应通过正常登录和导出流程更新账号文件。

## `refresh_token_invalidated`、401 或认证失败

这表示所选账号认证不可用。重新登录并导出该账号，然后替换账号池中的对应条目。增删或替换账号文件后，下次调用会自动重读，不需要重启 Codex。

MCP 单次派发不会自动换号；独立包装器自动模式最多换一个不同账号。最终失败后不得改用 Codex `auth.json` 或其他认证源。

## 模型自动选择失败

省略 `chat.model` 时，代理默认读取：

```text
%USERPROFILE%\.codex\models_cache.json
```

排查：

- 使用 ChatGPT 登录 Codex，让 Codex 正常刷新模型缓存。
- 确认 `CODEX_HOME` 指向实际 Codex 目录。
- 若设置 `GPTTOIMAGE_MODEL_CATALOG`，必须使用绝对路径和有效 `{ "models": [...] }` JSON。
- 不要把 cc-switch 或其他供应商的 `*-model-catalog.json` 当作 ChatGPT 模型来源。

也可以显式传入账号支持的 `model`；显式模型不会自动替换或重试。

## 指定模型不支持

当前账号池不按模型能力预选账号。显式模型失败时应确认：

- 模型 ID 是否准确。
- 当前账号是否有权使用该模型。
- 订阅、地区、账号状态和上游服务是否正常。

不要通过循环所有账号或猜测模型名扩大重试范围。

## 生图输出问题

- MCP `generate_image.out` 必须是绝对 `.png` 路径。
- MCP 拒绝覆盖已有文件；换一个新文件名。
- 输出父目录必须可写。
- 本地参考文件必须存在。
- 同一次请求中的多个本地参考文件必须位于同一文件系统根目录。
- URL 和 data URL 不受本地磁盘根目录限制。

请求尺寸是上游目标值；需要读取最终 PNG 才能确认实际像素尺寸和透明通道。

## 账号池一直繁忙

同一账号在 MCP 和独立包装器之间共用锁。不同账号可以并发，同一账号必须等待当前调用结束。

- MCP 派发最多等待 20 秒。
- 独立包装器默认等待 600 秒，可调整 `-QueueTimeoutSeconds`。
- 等待期间会重新扫描，新加入的有效账号可以被使用。

如果进程异常退出，系统 mutex 会由 Windows 释放；临时认证文件会在下一次使用同一账号运行目录时清理。

## PowerShell 执行策略

使用明确的进程级绕过，不需要修改系统全局策略：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\verify.ps1
```

项目显式调用 `npm.cmd`，以避免 `npm.ps1` 被执行策略拦截。

## Node 或 Bridge 路径错误

```powershell
Get-Command node.exe
Test-Path "$env:LOCALAPPDATA\gpttoimage\chatgpt-bridge\node_modules\chatgpt-bridge\dist\cli.js"
Test-Path 'D:\CodexTools\gpttoimage-session\invoke-pool-mcp.ps1'
```

若使用自定义位置，重新运行安装器并传入相同路径，不要手工移动正式安装目录。

## 更新

```powershell
git pull --ff-only
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

更新完成后完全重启 Codex。

## 报告问题

可以提供版本号、脱敏错误类别、退出码和不含身份信息的路径结构。不要提供账号文件、Token、邮箱、账号 ID、session、临时认证、配置备份或完整 `auth.json`。
