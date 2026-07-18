# 双路线文档消歧实施计划

> 实施依据：`docs/plans/2026-07-19-dual-route-documentation-design.md`

**目标：** 让普通使用者和 AI Agent 在任何入口文档中都能无歧义地区分 Codex MCP 与 Cockpit 当前账号包装器，并选择正确的安装、调用、验证和排障命令。

**实现方式：** 新建唯一权威架构文档，在 README 首屏放路由决策表；其余文档按职责引用权威定义。同步收紧安装器生成的 Agent 路由规则，但不改变生图运行逻辑。

**技术栈：** Markdown、Windows PowerShell 5.1、Pester 风格自包含测试脚本、Git。

## 任务 1：建立权威架构入口

**文件：**

- 新建：`docs/ARCHITECTURE.md`
- 修改：`README.md`

**步骤：**

1. 在 `docs/ARCHITECTURE.md` 定义两条路线的组件、数据流、认证源、重载方式、验证方式和禁止静默降级规则。
2. 区分安装器默认路径与本机当前部署路径，不把共享 Bridge CLI 误写成共享认证或共享入口。
3. 在 README 首屏加入决策表，并把安装、验证、更新和卸载按路线拆分。
4. 明确 `verify.ps1` 只读且仅验证 MCP；Cockpit 使用包装器 `-DryRun`。

## 任务 2：重构接口文档

**文件：**

- 修改：`docs/API.md`

**步骤：**

1. 标题改为不偏向某一路线的“调用接口文档”。
2. 首先给出路线选择规则和账号来源。
3. 分别描述 Cockpit PowerShell 接口与 MCP 工具接口。
4. 保留完整参数、返回值、多参考图和并发行为说明。
5. 为其他 Codex 对话提供两段互斥、明确指定路线的可复制指令。

## 任务 3：补齐排障与安全边界

**文件：**

- 修改：`docs/TROUBLESHOOTING.md`
- 修改：`SECURITY.md`

**步骤：**

1. 在排障文档先分诊路线，再提供 MCP 与 Cockpit 各自的检查命令。
2. 覆盖 MCP 安装位置错配、重启、OAuth、Cockpit 格式、账号刷新写回、本地参考图磁盘根目录和禁止回退。
3. 在安全文档分别说明 `auth.json`、Cockpit 源文件、临时认证文件和刷新写回。
4. 明确不得输出 token、邮箱、账号 ID、session 或临时认证内容。

## 任务 4：消除 AI 提示词歧义

**文件：**

- 修改：`examples/prompts.md`
- 修改：`install-cockpit-wrapper.ps1`
- 修改：`tests/run-cockpit-tests.ps1`

**步骤：**

1. 将提示词示例分为 Cockpit 当前账号与 MCP 两组，每个示例都点名入口。
2. 在安装器生成的 Cockpit Agent 管理块中加入明确优先级：本地订阅或当前指定账号生图使用包装器；`chat`、`health` 或显式 MCP 请求才使用 MCP。
3. 增加测试，确保生成的 Agent 块包含路线优先级并禁止静默降级。
4. 不修改实际图片生成、认证读取或刷新逻辑。

## 任务 5：一致性验证

**文件：**

- 检查：全部修改后的 Markdown、PowerShell 和测试文件

**步骤：**

1. 使用 `rg` 检查 `verify.ps1`、`DryRun`、`chatgpt_bridge.generate_image`、`generate-current-account.ps1` 和敏感字段相关描述。
2. 检查全部 Markdown 相对链接目标存在。
3. 运行：

   ```powershell
   npm.cmd test
   ```

4. 运行 Cockpit 安装器 `-WhatIf`，确认不会在预览模式写入文件。
5. 查看 `git diff --check` 和最终差异，确保只有预期文件变化且没有认证内容。
6. 提交文档与 Agent 路由更新；若本机已部署包装器，再运行安装器更新本机管理块，并报告备份与安装路径。

