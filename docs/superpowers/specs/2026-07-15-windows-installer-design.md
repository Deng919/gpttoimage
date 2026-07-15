# gpttoimage Windows 一键安装项目设计

## 目标

在空仓库 `Deng919/gpttoimage` 中建立一个 Windows PowerShell 一键安装项目，把固定版本的 `chatgpt-bridge` 注册为 Codex MCP 服务，让用户能够在 Codex 对话中通过 ChatGPT/Codex OAuth 调用 `generate_image`、`chat` 和 `health`。

项目不复制上游源码，不上传 OAuth、个人配置、生成图片或 `node_modules`。仓库只包含安装封装、验证工具、测试和文档。

## 用户场景

目标用户已经安装 Windows 版 Codex，拥有可用的 ChatGPT 订阅，并希望通过一次 PowerShell 命令完成：

1. 检查 Node.js、npm、Codex 配置和 OAuth。
2. 在用户目录安装固定版本 `chatgpt-bridge@0.3.0`。
3. 安全备份并更新 `~/.codex/config.toml`。
4. 执行上游健康检查和 MCP 握手。
5. 重启 Codex 后直接调用三个 MCP 工具。

## 方案选择

采用“固定版本本地 npm 安装 + 直接 Node 入口 + 标记块配置”方案。

未采用：

- `npx -y chatgpt-bridge mcp`：每次启动依赖 npm 缓存或网络，版本可能漂移。
- 复制上游源码：同步成本高，并混淆本项目与上游项目的维护边界。
- 常驻 HTTP 服务：Codex MCP 使用 stdio，不需要开放本地端口。

## 仓库结构

```text
gpttoimage/
├─ README.md
├─ LICENSE
├─ SECURITY.md
├─ package.json
├─ install.ps1
├─ uninstall.ps1
├─ verify.ps1
├─ scripts/
│  ├─ GptToImage.psm1
│  └─ verify-mcp.mjs
├─ tests/
│  └─ run-tests.ps1
├─ docs/
│  ├─ API.md
│  ├─ TROUBLESHOOTING.md
│  └─ superpowers/
│     └─ specs/
│        └─ 2026-07-15-windows-installer-design.md
└─ examples/
   └─ prompts.md
```

## 安装目录与参数

默认安装目录：

```text
%LOCALAPPDATA%\gpttoimage\chatgpt-bridge
```

默认 Codex 目录：

```text
%USERPROFILE%\.codex
```

`install.ps1` 提供：

- `-InstallDir <path>`：覆盖安装目录。
- `-CodexHome <path>`：覆盖 Codex 配置目录，便于测试和非标准环境。
- `-BridgeVersion <version>`：默认 `0.3.0`；显式覆盖时仍固定写入 `package-lock.json`。
- `-SkipDoctor`：只用于离线准备或测试；默认必须运行健康检查。
- `-WhatIf`：展示将执行的文件和配置变更，不写入磁盘。

`uninstall.ps1` 提供：

- `-InstallDir <path>`。
- `-CodexHome <path>`。
- `-RemoveFiles`：用户明确指定后才删除安装目录；默认只移除 MCP 配置。

## 组件职责

### `install.ps1`

负责流程编排：解析参数、调用模块函数、创建 npm 清单、执行 `npm install --save-exact`、运行 `doctor`、备份配置、写入 MCP 配置、执行 MCP 握手。任一步骤失败时停止，并在已经修改 Codex 配置的情况下恢复备份。

### `uninstall.ps1`

只移除本项目管理的标记块，不影响其他 MCP 服务。只有传入 `-RemoveFiles` 时才删除安装目录，并在删除前显示精确路径。

### `verify.ps1`

执行只读验证：检查 Node 入口、锁定版本、配置块数量、`doctor`、MCP 工具列表，以及未创建端口监听或计划任务。

### `scripts/GptToImage.psm1`

提供可测试的纯函数和受控文件操作：

- 生成 MCP TOML 标记块。
- 向配置文本添加或替换标记块。
- 从配置文本移除标记块。
- 检测未由本项目管理的同名 MCP 节并拒绝覆盖。
- 创建带时间戳的配置备份。
- 生成固定版本的 `package.json` 内容。

标记格式：

```toml
# >>> gpttoimage managed block >>>
[mcp_servers.chatgpt_bridge]
command = "C:\\...\\node.exe"
args = ["C:\\...\\node_modules\\chatgpt-bridge\\dist\\cli.js", "mcp"]
startup_timeout_sec = 30
tool_timeout_sec = 300
# <<< gpttoimage managed block <<<
```

### `scripts/verify-mcp.mjs`

启动本地 `chatgpt-bridge` Node 入口，通过 stdio 依次发送 MCP `initialize`、`notifications/initialized` 和 `tools/list`，验证返回工具准确包含：

- `generate_image`
- `chat`
- `health`

验证过程不调用生图，不消耗生图额度。

## 配置更新与回滚

安装器不得直接覆盖完整 `config.toml`。

流程：

1. 读取现有配置。
2. 如果存在本项目标记块，则替换标记块，实现幂等更新。
3. 如果存在无标记的 `[mcp_servers.chatgpt_bridge]`，停止并提示用户人工处理，避免覆盖未知配置。
4. 写入前创建带时间戳备份。
5. 将新内容写入同目录临时文件。
6. 使用 UTF-8 无 BOM 编码替换原文件。
7. 验证 MCP 握手；失败时恢复备份。

## 安全边界

- 不读取或输出 OAuth token 内容，只检查 `auth.json` 是否存在，并由上游 CLI 完成认证验证。
- 不把 `auth.json` 复制到安装目录。
- 不监听 TCP 端口，不创建 Windows 服务或计划任务。
- 不修改 PowerShell 执行策略。
- 不要求管理员权限。
- 不执行未固定版本的远程脚本。
- `.gitignore` 排除 `node_modules/`、`outputs/`、日志、备份、临时文件和认证文件。
- `SECURITY.md` 明确项目是非官方订阅桥接封装，仅建议个人本机使用。

## 测试策略

`tests/run-tests.ps1` 使用 PowerShell 内置能力，不依赖 Pester，所有写入均发生在测试临时目录。

必须覆盖：

1. 空配置添加标记块。
2. 保留现有 `anysearch`、`node_repl` 等节。
3. 重复安装只保留一个标记块。
4. 更新安装路径时替换旧块。
5. 卸载只移除管理块。
6. 遇到无标记同名节时拒绝覆盖。
7. Windows 路径中的空格、中文和反斜杠正确转义。
8. `-WhatIf` 不产生文件改动。
9. MCP 验证脚本能识别缺失工具并返回非零退出码。

实现阶段还需在隔离的临时 `CodexHome` 上运行安装、重复安装、验证和卸载的端到端测试，不触碰真实用户配置。

## 文档

`README.md` 以中文为主，包含：

- 项目定位与上游致谢。
- 前置条件。
- 一键安装、验证、升级和卸载命令。
- Codex 重启要求。
- 最短生图示例。
- 风险说明。

`docs/API.md` 记录三个 MCP 工具的完整参数、返回格式、参考图用法和可复制的对话模板。

`docs/TROUBLESHOOTING.md` 覆盖 Node/npm 缺失、OAuth 过期、MCP 未加载、限流、路径转义、执行策略和回滚方法。

`examples/prompts.md` 提供文生图、横版、竖版、参考图和健康检查的直接调用示例。

## 发布与许可证

- 仓库默认分支为 `main`。
- 首次提交包含完整可运行项目和测试，不提交 `node_modules`。
- 本项目脚本使用 MIT License。
- README 和 LICENSE 明确 `chatgpt-bridge` 是独立上游依赖，其版权与许可证归上游项目所有。
- 推送前运行全部单元和端到端测试，并检查提交内容不存在 OAuth、个人配置或生成图片。

## 完成标准

1. 新用户在 Windows PowerShell 中能用一条安装命令完成部署。
2. 安装脚本重复执行保持幂等。
3. 卸载不会破坏其他 Codex MCP 配置。
4. 自动测试和 MCP 握手全部通过。
5. README 与 API 文档足以让用户在新的 Codex 对话中直接生图。
6. 仓库只包含可公开内容，推送到 `https://github.com/Deng919/gpttoimage.git` 的 `main` 分支。
