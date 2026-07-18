# 双路线文档消歧设计

日期：2026-07-19

## 背景

`gpttoimage` 同时提供两条调用 ChatGPT Bridge 的路线：Codex MCP 路线，以及按次读取 Cockpit 当前账号的 PowerShell 包装器路线。两条路线可以共用同一个 Bridge CLI 文件，但入口、认证源、重载方式、验证命令和适用场景均不相同。

当前文档分别描述了这两条路线，但没有在统一入口先给出选择规则。其他 AI Agent 若只读取 README、API 文档或提示词示例中的某一部分，可能误选路线，或错误地把 `verify.ps1` 理解为 Cockpit 包装器的修复命令。

## 目标

- 同时服务普通使用者和 AI Agent。
- 建立一个权威架构说明，统一定义两条路线及选择规则。
- 让任何单篇入口文档都能快速指向正确路线。
- 明确验证、重载、认证和故障处理边界。
- 不在文档中暴露、要求输出或记录任何认证内容。

## 非目标

- 不改变 Bridge、MCP 或 Cockpit 包装器的运行逻辑。
- 不更换当前默认路径或上游版本。
- 不把两条路线合并为同一个运行入口。
- 不新增认证导入、账号管理或自动降级功能。

## 架构定义

### 路线 A：Codex MCP

- 安装入口：`install.ps1`
- Codex 工具：`chatgpt_bridge.generate_image`、`chatgpt_bridge.chat`、`chatgpt_bridge.health`
- 认证源：`%USERPROFILE%\.codex\auth.json`
- 默认 Bridge 安装目录：`%LOCALAPPDATA%\gpttoimage\chatgpt-bridge`
- 配置位置：`%USERPROFILE%\.codex\config.toml`
- 重载方式：MCP 配置或安装发生变化后完全重启 Codex
- 验证方式：仓库根目录的 `verify.ps1`
- 适用场景：用户明确要求 MCP、需要 `chat`/`health`，或没有要求使用 Cockpit 当前账号

### 路线 B：Cockpit 当前账号包装器

- 安装入口：`install-cockpit-wrapper.ps1`
- 调用入口：`D:\CodexTools\gpttoimage-session\generate-current-account.ps1`
- 账号源：`D:\CodexTools\codexID\codexID.txt`
- Bridge CLI：由包装器配置的本地 `chatgpt-bridge` CLI
- 临时认证目录：`%LOCALAPPDATA%\gpttoimage\session-runtime`
- 重载方式：每次调用重新读取 Cockpit 文件；替换账号文件后无需重启 Codex
- 验证方式：调用包装器的 `-DryRun`
- 适用场景：用户明确要求使用指定账号、Cockpit 当前账号、本地 ChatGPT 订阅账号，或 Agent 指令明确要求该路线

### 强制选择规则

1. 用户明确指定工具或路线时，服从用户选择。
2. 用户要求使用 Cockpit 当前账号或指定账号生图时，使用路线 B。
3. 用户要求 `chat`、`health` 或明确要求 MCP 时，使用路线 A。
4. 普通“生图”请求按安装后的 Agent 规则选择；若 Agent 规则将本地订阅生图指向 Cockpit，则使用路线 B。
5. 任一路线认证或调用失败时，报告该路线的错误，不得静默切换账号、认证源或生图服务。
6. `verify.ps1` 只验证 MCP 安装和握手，不修复配置，也不验证 Cockpit 包装器。

## 文档结构

### `README.md`

首屏说明项目包含两条路线，并提供决策表。安装、验证和使用说明按路线分区，避免在同一流程中交叉使用命令。链接到架构、API、排障和安全文档。

### `docs/ARCHITECTURE.md`

作为唯一权威架构说明，包含：

- 两条路线的组件、数据流和职责边界；
- 选择优先级与禁止静默降级规则；
- 安装路径与运行时路径的关系；
- 认证生命周期和重载差异；
- 验证命令对应关系；
- 参考图限制和并发行为。

其他文档不重复实现细节，只保留执行所需摘要并链接回该文档。

### `docs/API.md`

改为“调用接口文档”，先放路线选择提示，再分别描述 Cockpit CLI 接口和 MCP 工具接口。每一部分明确账号来源、适用条件、返回值和错误行为。

### `docs/TROUBLESHOOTING.md`

先按路线分诊，再分别提供故障树。明确 `verify.ps1` 与 `-DryRun` 的不同作用，并覆盖账号文件格式、刷新写回、MCP 重启和路径错配问题。

### `SECURITY.md`

覆盖两套认证模型：MCP `auth.json`，以及 Cockpit 源文件、临时认证文件和刷新写回。明确禁止输出 token、邮箱、账号 ID、session 或临时认证内容。

### `examples/prompts.md`

示例分为 Cockpit 当前账号和 MCP 两组。每个示例明确指定路线；删除会让 Agent 默认选错入口的模糊表达。

## 路径说明原则

- “仓库默认值”“安装器默认值”和“本机当前部署值”必须使用不同措辞。
- `install.ps1` 默认安装到 `%LOCALAPPDATA%\gpttoimage\chatgpt-bridge`，但本机 MCP 与 Cockpit 包装器可以指向另一套现有 Bridge CLI。
- 文档不得暗示 `install.ps1` 会安装或更新 Cockpit 包装器。
- 文档不得暗示 `uninstall.ps1` 会删除 Cockpit 包装器、账号文件或 Cockpit Agent 规则。

## 参考图与并发约束

- 两条路线的上游接口均最多接受 8 个参考输入。
- Cockpit 包装器的多个本地参考图必须位于同一文件系统根目录；URL 和 data URL 不受该限制。
- Cockpit 多参考图必须通过 PowerShell 数组传入。
- Cockpit 包装器按账号文件路径使用 mutex 串行化调用，并在源账号未被替换时安全写回刷新后的认证字段。

## 验证标准

- 文档中所有路线名称、命令、路径和参数与脚本实现一致。
- 搜索 `verify.ps1` 时，所有描述都明确其只读、仅 MCP 的职责。
- 搜索 `DryRun` 时，所有描述都明确其仅校验 Cockpit 输入且不调用上游。
- README、API、排障、安全和示例中不存在相互冲突的默认路线。
- 所有 Markdown 相对链接可解析。
- PowerShell 测试套件保持通过，证明文档改动没有意外影响项目文件。

