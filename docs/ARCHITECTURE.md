# gpttoimage 架构与路线选择

本文档是 `gpttoimage` 两条调用路线的权威说明。README、接口、排障、安全和示例文档如有路线定义冲突，以本文为准。

## 架构结论

`gpttoimage` 不是单一入口，而是两个独立适配层：

- **Codex MCP**：把 Bridge 作为 Codex MCP 服务运行，认证来自 Codex `auth.json`。
- **Cockpit 账号池包装器**：每次调用前扫描本地 Cockpit TXT/JSON 池，锁定一个空闲账号，创建隔离的临时 Bridge 认证文件，然后直接执行 Bridge 的 `image` CLI。

两条路线可以使用同一个 `node.exe` 和同一个 `dist\cli.js`，但这不表示它们共享认证源、调用入口、验证命令或重载行为。

```mermaid
flowchart LR
    U["用户 / Codex"]

    subgraph A["路线 A：Codex MCP"]
        MT["chatgpt_bridge 工具"] --> MP["动态 MCP 代理"]
        MP --> MC["Bridge CLI: mcp"]
        MA[".codex/auth.json"] --> MC
        MC --> UP1["ChatGPT 上游"]
    end

    subgraph B["路线 B：Cockpit 账号池"]
        PW["generate-current-account.ps1"] --> CJ["codexID/*.(txt|json)"]
        PW --> PL["CockpitPool 调度与账号锁"]
        PW --> TA["受限临时 auth"]
        TA --> IC["Bridge CLI: image"]
        IC --> UP2["ChatGPT 上游"]
        IC -. "认证刷新后安全写回" .-> CJ
    end

    U --> MT
    U --> PW
```

## 路由优先级

按以下顺序选择，命中后停止：

1. 用户明确指定工具或路线：使用用户指定项。
2. 用户要求使用 Cockpit 账号池、显式 Cockpit 账号或本地订阅账号生图：使用 Cockpit 包装器。
3. 用户要求 `chat`、`health` 或明确要求 MCP：使用 `chatgpt_bridge` MCP。
4. 普通生图请求：遵守当前 Agent 指令；安装 Cockpit Agent 管理块后，本地订阅生图使用 Cockpit 包装器。

无论哪条路线失败，都必须原样报告该路线的安全错误，不能静默切换账号、认证源、MCP 或其他生图服务。

## 路线 A：Codex MCP

### 组件与职责

| 组件 | 默认位置或名称 | 职责 |
| --- | --- | --- |
| 安装器 | 仓库根目录 `install.ps1` | 安装固定 Bridge、管理 Codex MCP 配置并做首次握手 |
| Bridge 运行目录 | `%LOCALAPPDATA%\gpttoimage\chatgpt-bridge` | `install.ps1` 的默认安装目标 |
| 动态代理 | 安装目录下 `gpttoimage-mcp-proxy.mjs` | 转发 MCP；仅为省略模型的 `chat` 动态选择并做窄条件重试 |
| MCP 配置 | `%USERPROFILE%\.codex\config.toml` | 定义 `chatgpt_bridge` 的 Node、代理、Bridge CLI 和超时 |
| MCP 认证 | `%USERPROFILE%\.codex\auth.json` | 由 Bridge 读取和刷新；本项目不复制其内容 |
| 验证器 | 仓库根目录 `verify.ps1` | 只读核对指定安装目录、管理块、doctor 和 MCP 工具握手 |
| 卸载器 | 仓库根目录 `uninstall.ps1` | 只处理 MCP 管理块和所指定的 MCP 安装目录 |

MCP 提供：

- `chatgpt_bridge.generate_image`
- `chatgpt_bridge.chat`
- `chatgpt_bridge.health`

### 生命周期

省略 `chatgpt_bridge.chat` 的 `model` 时，代理在每次调用时重新读取 `CODEX_HOME`（默认 `%USERPROFILE%\.codex`）中最新的有效 `*-model-catalog.json`，筛选当前可见、API 可用的文本模型并按数值优先级尝试。只有上游明确表示候选模型不支持 ChatGPT Codex 账号时才换下一个；其他错误立即返回。明确传入 `model` 时严格透传，绝不替换或重试。

`generate_image`、`health`、其他请求和通知都不参与模型选择。代理不会改变 MCP/Cockpit 的路由边界，也不直接读取或保存认证内容。

`install.ps1` 写入或更新 MCP 配置后，Codex 需要完全重启才能重新加载代理。仅新建对话不保证重载 MCP。模型目录本身在每次 `chat` 时重读，部署生效后无需为模型目录更新重启 Codex。

`verify.ps1` 没有修复逻辑。它默认验证 `%LOCALAPPDATA%\gpttoimage\chatgpt-bridge` 的代理文件、Bridge、管理块和经代理的 MCP 握手；如果 MCP 指向其他 Bridge 目录，必须显式传入同一个 `-InstallDir` 和必要的 `-NodePath`。

## 路线 B：Cockpit 账号池包装器

### 组件与职责

| 组件 | 当前仓库默认值 | 职责 |
| --- | --- | --- |
| 安装器 | `install-cockpit-wrapper.ps1` | 安装包装器并管理全局 Agent 路由块 |
| 包装器入口 | `D:\CodexTools\gpttoimage-session\generate-current-account.ps1` | 校验参数、调度账号、调用单账号模块并输出安全 JSON |
| 账号池模块 | `CockpitPool.psm1` | 扫描、过滤、去重、锁定、排队和一次换号重试 |
| 单账号模块 | `CockpitImage.psm1` | 临时认证、Bridge 调用、脱敏和刷新合并写回 |
| 账号源 | `D:\CodexTools\codexID\*.txt`、`*.json` | 顶层 Cockpit JSON 数组；每个文件可含多个账号 |
| Bridge CLI | `D:\Desktop\AI\chatgpt-bridge\node_modules\chatgpt-bridge\dist\cli.js` | 由当前入口脚本的默认参数指定，直接执行 `image` 命令 |
| Node | `C:\Users\xun\AppData\Local\Programs\nodejs\node.exe` | 由当前入口脚本的默认参数指定 |
| 临时认证目录 | `%LOCALAPPDATA%\gpttoimage\session-runtime` | 保存单次调用的受限临时认证文件 |

这些是**当前仓库随附入口脚本的默认值**，不是 `install.ps1` 的 MCP 默认安装值。修改源入口脚本的默认参数或使用模块级参数可以部署到其他路径。

### 账号发现与单次调用流程

1. 校验提示词、绝对 PNG 输出路径、尺寸、质量和参考输入。
2. 非递归扫描账号目录第一层全部 `*.txt` 和 `*.json`；跳过 malformed 文件和无效数组项，按内部账号声明去重。
3. 随机化有效候选并非阻塞尝试账号 mutex。不同账号可并行，同一账号跨文件重复时仍串行。
4. 全部繁忙时每 250 ms 重扫，默认等待最多 600 秒，新加入的账号可在等待期间生效。
5. 锁定账号后重新读取来源并验证目标仍然存在。
6. 在 `%LOCALAPPDATA%\gpttoimage\session-runtime\<账号哈希>` 创建受限临时认证，直接执行 Bridge `image` 命令。
7. 若 Bridge 刷新认证，使用文件级短锁重新读取最新数组，通过内部账号声明定位目标，只合并五个认证字段并原子写回。
8. 其他账号或元数据变化不会阻止合并；目标账号被替换、删除、复制或自行变化时跳过写回。
9. 首次调用失败且输出不存在时，自动模式排除已尝试账号并换号重试一次。显式 `AccountFile + AccountIndex` 不换号。
10. 无论成功或失败，删除本账号临时认证并释放账号 mutex。

包装器不会读取或回退到 `%USERPROFILE%\.codex\auth.json`。增删账号池文件后无需重启 Codex。

### `-DryRun` 的边界

`-DryRun` 会校验普通参数并扫描账号池，返回文件数、有效账号数、无效文件数、无效项数和重复账号数。它不会获取账号执行锁、检查 Node 或 Bridge CLI、调用上游或创建输出图片。因此它不是端到端连接检查；要验证真实连通性，需要执行一次明确的低质量实际生图。

## 参考图限制

两条路线都最多接受 8 个参考输入。

Cockpit 包装器还具有以下本地路径约束：

- 本地参考图必须使用绝对路径。
- 同一次调用中的本地参考图必须位于同一文件系统根目录，例如全部在 `D:\`。
- 多个参考输入要通过 PowerShell 数组传给 `-Reference`。
- HTTP(S) URL 与 data URL 不受本地磁盘根目录约束。

包装器把 Bridge 子进程工作目录设为本地参考图的最小公共目录，以满足上游附件根目录限制。

## 安装位置与本机部署不是同一个概念

必须区分三类路径：

- **MCP 安装器默认值**：`install.ps1` 默认使用 `%LOCALAPPDATA%\gpttoimage\chatgpt-bridge`。
- **Cockpit 入口脚本默认值**：当前脚本默认使用 `D:\Desktop\AI\chatgpt-bridge\...\cli.js`。
- **本机实际 MCP 配置值**：由 `%USERPROFILE%\.codex\config.toml` 决定，可能等于上述任一位置，也可能是自定义位置。

共享同一个 Bridge CLI 是允许的，但验证时仍要按入口选择正确命令：MCP 用 `verify.ps1` 并传入实际 `-InstallDir`；Cockpit 格式检查用包装器 `-DryRun`。

## 安全边界

- 文档、AI 回复、日志和 Issue 中不得包含 token、邮箱、账号 ID、session、Cockpit 内容或临时认证内容。
- MCP `auth.json` 的读取与刷新由固定版本 Bridge 负责。
- Cockpit 包装器只在受限临时文件中提供单次认证，并对 Bridge 错误做脱敏。
- 认证失败时不允许静默切换路线，因为那可能在错误账号下产生付费或隐私相关操作。

详细要求见 [安全策略](../SECURITY.md)，操作故障见 [Windows 故障排查](TROUBLESHOOTING.md)。
