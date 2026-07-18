# Security Policy

## 项目边界

本项目是非官方 Windows 封装，不隶属于 OpenAI，也不包含 `chatgpt-bridge` 上游源码。仓库内的安全报告应聚焦安装器、PowerShell 包装器、Codex 配置管理和本地认证处理；上游依赖问题应报告给对应维护者。

## 两套认证模型

### Codex MCP

- 认证源：`%USERPROFILE%\.codex\auth.json`。
- 本项目只在安装时检查文件是否存在，不需要也不应输出其内容。
- token 的读取和刷新由固定版本的 Bridge 处理。

### Cockpit 当前账号包装器

- 账号源：`D:\CodexTools\codexID\codexID.txt`。
- 文件必须是恰好包含一个账号对象的 Cockpit JSON 数组。
- 包装器为单次调用创建仅当前 Windows 用户可访问的临时认证文件，结束后删除。
- Bridge 轮换认证后，包装器验证账号一致性，只写回必要认证字段，并使用原子替换。
- 如果调用期间账号源发生变化，包装器跳过写回，避免覆盖新账号。
- 包装器不会回退到 Codex `auth.json` 或其他账号。

## 禁止披露的信息

不得在 Git、Issue、日志、搜索请求、AI 提示词、AI 回复、截图或诊断输出中复制、打印、概述或记录：

- OAuth、ID、Access 或 Refresh token；
- Cockpit 导出内容；
- 邮箱、账号 ID 或 session；
- 临时认证文件内容；
- `auth.json` 内容；
- 配置备份或 Agent 备份中可能包含的敏感信息。

允许报告的内容仅限不含身份信息的状态，例如工具是否存在、脱敏错误类别、退出码、输出图片路径、文件大小和耗时。

## 路由安全

认证或验证失败时，不得静默切换到另一条路线、另一个账号或其他生图服务。静默降级可能导致在错误账号下执行操作，也会掩盖真正的认证问题。

`verify.ps1` 只读验证 MCP；Cockpit 的 `-DryRun` 只校验账号文件和普通参数。两者都不能替代另一条路线的检查。

## 私密漏洞报告

请使用 GitHub Security Advisories 向 `Deng919/gpttoimage` 私密报告本仓库范围内的漏洞。报告中使用合成数据和脱敏日志，不要附加真实认证文件或 token。
