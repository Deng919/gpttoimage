# gpttoimage 架构说明

本文是当前运行架构的权威说明。历史设计稿保留在 `docs/superpowers` 与 `docs/plans`，其中关于旧版“双认证路线”的内容不再代表当前实现。

## 总体结构

```mermaid
flowchart LR
    C[Codex] --> P[MCP 动态代理]
    P --> M[Bridge MCP 工具目录]
    P --> R[账号池 MCP Runner]
    W[PowerShell 生图/对话包装器] --> L[CockpitPool]
    R --> L
    L --> A[codexID 顶层 TXT/JSON]
    L --> T[按账号隔离的临时 auth]
    T --> B[chatgpt-bridge]
    B --> U[ChatGPT 上游]
    B -.认证刷新.-> L
    L -.一致性校验后写回.-> A
```

MCP 代理仍启动一个未认证的 Bridge MCP 子进程，用于 `initialize`、`tools/list` 和通知协议。所有 `tools/call` 请求都转交账号池 Runner；Runner 选定账号后创建单次临时认证，再启动真正的 Bridge MCP 客户端完成调用。

因此 `generate_image`、`chat` 和 `health` 共用同一账号池，不读取或回退到 Codex `auth.json`。

## 组件职责

| 组件 | 默认位置 | 职责 |
| --- | --- | --- |
| `install.ps1` | 仓库根目录 | 安装 Bridge、账号池运行时、MCP 代理和 Codex 配置 |
| Bridge | `%LOCALAPPDATA%\gpttoimage\chatgpt-bridge` | 提供上游 CLI 与 MCP 实现 |
| MCP 代理 | Bridge 目录下 `gpttoimage-mcp-proxy.mjs` | 工具目录改写、动态模型选择、账号池派发 |
| 账号池运行时 | `D:\CodexTools\gpttoimage-session` | 账号扫描、锁、临时认证、MCP/CLI 调用和脱敏 |
| 账号源 | `D:\CodexTools\codexID\*.txt`、`*.json` | Cockpit JSON 数组；每个文件可含多个账号 |
| 临时认证根目录 | `%LOCALAPPDATA%\gpttoimage\session-runtime` | 按账号哈希隔离的短生命周期认证文件 |
| MCP 配置 | `%USERPROFILE%\.codex\config.toml` | 启动代理并传入 Bridge、Runner、账号目录和运行时路径 |

自定义安装路径时，配置管理块保存解析后的绝对路径。代理不会猜测另一个账号目录或 Runner。

## MCP 调用流程

1. Codex 向代理发送 JSON-RPC 请求。
2. `initialize`、`tools/list` 和通知交给长期运行的 Bridge MCP 子进程。
3. 代理改写工具说明：标明账号池认证，并要求 `generate_image.out` 是新 PNG 的绝对路径。
4. `tools/call` 进入 `Invoke-PoolMcp.ps1`。
5. 生图先按规范化输出路径取得哈希 mutex 并在锁内检查文件不存在；Runner 再非递归扫描账号目录、校验、去重并尝试取得账号 mutex，全部繁忙时最多等待 20 秒。
6. Runner 为所选账号创建受限临时认证，启动 `pool-tool-client.mjs`，再由该客户端调用 Bridge MCP。
7. Bridge 完成 `generate_image`、`chat` 或 `health`。
8. Runner 读取可能刷新的认证，只合并允许的认证字段，并在一致性检查通过后原子写回来源文件。
9. 响应先脱敏，再返回代理；临时认证和账号锁在 `finally` 中清理。

一次 MCP 派发只选择一个账号。失败时不会在 Runner 内换号，也不会使用另一个认证源。

## 动态聊天模型

若 `chat` 明确提供 `model`，代理原样传递，不替换、不重试。

若省略 `model`：

1. 读取 `GPTTOIMAGE_MODEL_CATALOG` 指定的绝对文件；若未设置，则读取 `CODEX_HOME\models_cache.json`。
2. 只保留 OpenAI 风格的文本模型、`visibility=list` 且 `supported_in_api=true` 的条目。
3. 按数值优先级和模型名排序、去重。
4. 只有上游精确返回“该候选模型不支持 ChatGPT 账号”时才尝试下一个候选。

每个候选都会形成一次新的账号池派发，因此可能选中不同的空闲账号。这不是按模型能力匹配账号；认证、额度、限流、附件和普通错误不会触发候选重试。

第三方 `*-model-catalog.json` 不参与选择。这样可以防止代理把其他供应商模型误当成 ChatGPT 上游模型。

## 独立包装器

`generate-current-account.ps1` 和 `chat-current-account.ps1` 直接使用 `CockpitPool.psm1`，不经过 Codex MCP 代理。

独立包装器默认等待空闲账号 600 秒。自动模式最多尝试两个不同账号；同时指定 `AccountFile` 与 `AccountIndex` 时只尝试指定账号。生图已经创建输出文件后不会换号重试。

独立聊天包装器的 `model` 来自请求 JSON；省略时使用 Bridge CLI 默认值，不会调用 MCP 代理的模型目录逻辑。

## 账号发现与锁

- 只扫描账号目录第一层的 `.txt` 和 `.json`。
- 文件必须是 UTF-8 Cockpit JSON 数组。
- malformed 文件和无效数组项会被跳过，只要仍有有效账号即可继续。
- 同一内部账号即使出现在多个文件中也只进入候选池一次，并共用同一个 mutex。
- 不同账号可以并发；同一账号在 MCP 与独立包装器之间串行；同一生图输出路径也跨账号串行。
- 等待期间会重新扫描，因此增删账号文件无需重启 Codex。

当前调度不查询订阅等级、模型权限或剩余额度，也没有持久故障冷却。

## 认证刷新与安全边界

临时认证文件只允许当前 Windows 用户访问。Bridge 执行后，刷新写回以账号身份和原始认证指纹为前提；目标账号被替换、删除、复制或自行变化时跳过写回，避免覆盖新数据。

公开错误不得包含 Token、邮箱、账号 ID、账号哈希、源路径、运行时路径或临时认证路径。Runner 启动前的错误使用固定提示；子进程 stderr 不进入 MCP stdout。

任何失败都不得静默回退到 Codex `auth.json`、Bridge 的其他登录、更多账号或其他服务。

## 重载与验证

- 修改 MCP 配置或代理后，需要完全重启 Codex。
- 修改账号池文件后，下一次调用会自动重读，无需重启。
- `verify.ps1` 只读核对安装文件、管理块、账号池扫描和 MCP 工具握手。
- `-DryRun` 只校验普通参数与账号池文件，不调用上游，也不能证明额度可用。
