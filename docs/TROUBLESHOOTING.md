# Windows 故障排查

先确认故障属于哪条路线。两条路线的认证、检查命令和重载行为不同，不能交叉诊断。

| 现象或调用方式 | 路线 | 首个检查命令 |
| --- | --- | --- |
| Codex 中找不到 `chatgpt_bridge`，或 `chat` / `health` 失败 | MCP | 仓库根目录 `verify.ps1` |
| 执行 `generate-current-account.ps1` 失败 | Cockpit | 同一包装器加 `-DryRun` |
| 不确定正在用哪个账号源 | 先看调用入口 | MCP 用 `auth.json`；包装器扫描 `codexID\*.txt` 和 `*.json` |

完整边界见 [架构说明](ARCHITECTURE.md)。任何认证错误都不应通过静默切换路线来规避。

## MCP 路线

### 运行只读验证

所有命令默认在仓库根目录执行：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\verify.ps1
```

`verify.ps1` 只读检查 Node.js、指定安装目录的固定版本清单、动态代理、Bridge CLI、Codex MCP 管理块、上游 `doctor` 和经代理的 MCP 工具列表。它**不会修改或修复配置**，也**不会检查 Cockpit 包装器**。

它默认检查：

```text
%LOCALAPPDATA%\gpttoimage\chatgpt-bridge
```

如果 `%USERPROFILE%\.codex\config.toml` 指向其他 Bridge 目录，传入相同位置：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\verify.ps1 `
  -InstallDir "D:\Desktop\AI\chatgpt-bridge"
```

若 Node 路径也是自定义值，再传 `-NodePath`。路径不一致时的失败表示“验证参数与 MCP 配置不一致”，不等同于 Bridge 一定损坏。

### Codex 中没有 MCP 工具

1. 用实际 MCP 安装目录运行 `verify.ps1`，确认列出 `chat`、`generate_image` 和 `health`。
2. 完全退出所有 Codex 窗口后重新启动。只新建对话不保证重载 MCP。
3. 检查 `%USERPROFILE%\.codex\config.toml` 中是否只有一个 gpttoimage MCP 管理块。
4. 确认块内 `command` 指向存在的 `node.exe`，`args` 第一个值指向安装目录的 `gpttoimage-mcp-proxy.mjs`，`--cli` 后的值指向存在的 `dist\cli.js`。

安装器遇到无管理标记的 `[mcp_servers.chatgpt_bridge]` 会停止，避免覆盖用户自建服务。确认归属后再重命名或手工处理旧节。

### `chat` 报模型不支持

先确认调用没有显式传入旧模型。正常调用应省略 `model`，由代理读取当前 Codex 模型目录；用户明确指定模型时代理按设计不会替换它。

若省略模型仍失败：

1. 用实际安装目录运行 `verify.ps1`，确认代理、配置和 MCP 握手通过。
2. 完全退出并重启 Codex，确保当前 MCP 进程已使用新代理；只新建对话不够。
3. 确认 `%USERPROFILE%\.codex` 中存在有效的 `*-model-catalog.json`，但不要把目录内容或认证文件粘贴到聊天或 Issue。
4. 不要让 Agent 自行轮询模型。代理只会对精确的“不支持 ChatGPT Codex 账号”错误尝试目录中的下一个候选；认证、额度、限流、附件或普通错误会直接返回。

如需严格测试某个模型，可显式传入；失败即代表该显式请求失败，不会触发动态回退。

### OAuth 文件不存在或过期

只检查文件是否存在，不要读取或打印内容：

```powershell
Test-Path "$env:USERPROFILE\.codex\auth.json"
```

若不存在或 `chatgpt_bridge.health` 返回认证错误，重新登录 Codex。上游建议的交互式命令是：

```powershell
npx.cmd '@openai/codex' login
```

登录会打开浏览器。不要把 `auth.json` 内容粘贴到 Issue、日志或聊天中。

### 手工运行 MCP Bridge doctor

默认安装位置：

```powershell
$install = "$env:LOCALAPPDATA\gpttoimage\chatgpt-bridge"
$node = (Get-Command node.exe).Source
& $node "$install\node_modules\chatgpt-bridge\dist\cli.js" doctor
```

若 Bridge 在自定义目录，修改 `$install`。自定义 `CodexHome` 时，只为当前进程设置：

```powershell
$env:CODEX_HOME = "D:\Path\To\codex-home"
```

### MCP 配置恢复

安装和卸载会在 `config.toml` 同目录生成：

```text
config.toml.gpttoimage-YYYYMMDD-HHMMSS-mmm.bak
```

列出备份：

```powershell
$codexHome = "$env:USERPROFILE\.codex"
Get-ChildItem -LiteralPath $codexHome -Filter 'config.toml.gpttoimage-*.bak' |
  Sort-Object LastWriteTime -Descending |
  Select-Object -First 5 FullName, LastWriteTime
```

确认路径后恢复，并重启 Codex：

```powershell
Copy-Item -LiteralPath "<完整备份路径>" `
  -Destination "$env:USERPROFILE\.codex\config.toml" -Force
```

## Cockpit 账号池路线

### 运行只读格式校验

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File D:\CodexTools\gpttoimage-session\generate-current-account.ps1 `
  -Prompt "dry-run" `
  -Out D:\Downloads\gpttoimage-tests\dry-run.png `
  -DryRun
```

`-DryRun` 只检查普通参数并扫描 Cockpit 池，不获取账号执行锁，不检查 Node、Bridge CLI 或上游连通性，也不会创建 PNG。不要使用 `verify.ps1` 检查这条路线。

### Cockpit 池文件格式错误

默认扫描范围：

```text
D:\CodexTools\codexID\*.txt
D:\CodexTools\codexID\*.json
```

要求：

- 只扫描目录第一层 TXT 和 JSON 文件，不递归；
- 每个受支持文件是 UTF-8 有效 JSON；
- 顶层是数组，可包含零个、一个或多个账号；
- 必需认证字段存在且非空；
- JWT 账号声明与 `account_id` 一致；
- `last_refresh` 是有效 ISO-8601 时间。

自动模式会跳过 malformed 文件和无效数组项，只在没有任何有效唯一账号时失败。不要让 AI、日志或诊断命令显示文件内容。若某项格式错误，从 Cockpit 重新导出并替换对应 TXT/JSON。

### 新账号未进入池

包装器每次调用及排队期间都会重新扫描，不使用进程缓存，因此不需要重启 Codex。检查：

1. 调用入口确实是 `generate-current-account.ps1`，而不是 `chatgpt_bridge.generate_image`。
2. 文件扩展名是 `.txt` 或 `.json`，位于默认目录第一层而非子目录。
3. 文件顶层是数组，目标项通过必要字段和 JWT 账号一致性校验。
4. `-DryRun` 的 `valid_accounts` 已增加；不要要求它输出账号、邮箱或 ID 来确认身份。
5. 同一内部账号会按账号声明去重并串行，不会因复制成多个 TXT/JSON 而增加并发数。

包装器不会回退到 `auth.json`。自动池仅按契约在首次失败且无输出时换号重试一次；第二次失败后应修复 Cockpit 文件或上游问题。

### 账号池繁忙或排队超时

- 不同有效账号可以并行，同一账号始终串行。
- 全部账号繁忙时默认等待 600 秒，并每 250 ms 重扫目录。
- 可用 `-QueueTimeoutSeconds` 调整 1–86400 秒范围内的等待时间。
- 复制同一账号到多个文件不会增加容量；应加入不同的有效账号。

### 刷新写回状态

成功结果中的 `auth_update`：

- `Unchanged`：没有需要写回的认证变化。
- `Updated`：刷新后的五个认证字段已安全写回。
- `SkippedSourceChanged`：调用期间账号源被替换，包装器为保护新账号而跳过写回。

若持续出现 `SkippedSourceChanged`，避免在生图执行期间更换账号文件。不要手工编辑刷新字段。

### 包装器、Node 或 Bridge 路径不存在

先检查路径是否存在，不读取任何认证文件：

```powershell
Test-Path 'D:\CodexTools\gpttoimage-session\generate-current-account.ps1'
Test-Path 'C:\Users\xun\AppData\Local\Programs\nodejs\node.exe'
Test-Path 'D:\Desktop\AI\chatgpt-bridge\node_modules\chatgpt-bridge\dist\cli.js'
```

`-DryRun` 不检查后两个依赖，所以池校验成功但实际生图仍可能因路径不存在而失败。重新运行 `install-cockpit-wrapper.ps1` 只会重新部署入口、两个模块和 Agent 管理块，不会安装 Bridge 依赖。

### 本地参考图错误

- 最多 8 个参考输入。
- 本地文件必须存在并使用绝对路径。
- 同一次调用中的本地文件必须位于同一文件系统根目录；不能同时传 `C:\...` 和 `D:\...`。
- 多图要用 `-Command` 和 `-Reference @('a','b')`。
- HTTP(S) URL 和 data URL 不受磁盘根目录限制。

## 两条路线都适用

### Node.js、npm 或执行策略

Bridge 要求 Node.js 22 或更高版本：

```powershell
node --version
Get-Command node.exe
Get-Command npm.cmd
```

若 `npm` 报“禁止运行 npm.ps1”，不要全局放宽执行策略；使用 `npm.cmd`。运行仓库脚本时只为当前进程绕过：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

### 超时、限流或上游错误

- MCP 先调用 `chatgpt_bridge.health`；该结果只代表 MCP 认证。
- Cockpit 没有 `health`，端到端确认需要执行一次低质量实际生图。
- 降低调用频率；ChatGPT 订阅仍受账号额度和速率限制。
- 高质量图片通常耗时更长；MCP 工具超时默认 300 秒。
- 输出使用绝对 PNG 路径，并确保父目录可写。

### 中文、空格和反斜杠路径

PowerShell 路径使用引号。JSON 示例中的反斜杠写成 `\\`；PowerShell 或 Codex 自然语言指令中直接写 `D:\Images\result.png`。

### 清理边界

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1 -RemoveFiles
```

这两个命令只处理 MCP 管理块及所指定的 MCP 安装目录，不会删除 Cockpit 包装器、账号文件或 Cockpit Agent 管理块。不要手工删除整个 `.codex` 目录。
