# gpttoimage 调用接口

所有接口使用同一个 Cockpit 账号池。Codex MCP 适合对话内调用；PowerShell 包装器适合脚本、显式账号和较长的账号排队。

## Codex MCP

MCP 服务名为 `chatgpt_bridge`。安装或修改配置后，需要完全重启 Codex。

### `generate_image`

| 参数 | 类型 | 必填 | 默认值/限制 | 说明 |
| --- | --- | --- | --- | --- |
| `prompt` | string | 是 | 非空 | 图片描述 |
| `out` | string | 是 | 绝对 `.png` 路径 | 必须是新文件，拒绝覆盖 |
| `size` | string | 否 | `1024x1024` | `1024x1024`、`1024x1536`、`1536x1024`、`auto` |
| `quality` | string | 否 | `high` | `low`、`medium`、`high`、`auto` |
| `references` | string[] | 否 | 最多 8 个 | 本地路径、HTTP(S) URL 或 data URL |

```json
{
  "prompt": "电影感雨夜重庆街景，湿润路面反射霓虹，无文字无水印",
  "out": "D:\\Images\\chongqing-night.png",
  "size": "1536x1024",
  "quality": "high",
  "references": []
}
```

参考图用于内容、风格或构图引导，不保证逐像素保留。多个本地参考文件必须位于同一文件系统根目录。

相同的规范化输出路径使用跨进程锁；等待另一个请求结束后会再次检查目标是否已创建，因此不同账号也不能并发覆盖同一个文件。

### `chat`

| 参数 | 类型 | 必填 | 默认值/限制 | 说明 |
| --- | --- | --- | --- | --- |
| `prompt` | string | 是 | 非空 | 用户消息 |
| `system` | string | 否 | 无 | 系统或开发者指令 |
| `model` | string | 否 | 动态选择 | 显式值严格透传 |
| `attachments` | string[] | 否 | 由 Bridge 限制 | 本地文件或 URL |

```json
{
  "prompt": "比较两张界面截图，列出最明显的五处差异。",
  "system": "按严重程度排序。",
  "attachments": [
    "D:\\Screenshots\\before.png",
    "D:\\Screenshots\\after.png"
  ]
}
```

省略 `model` 时，代理读取 `CODEX_HOME\models_cache.json` 并筛选 OpenAI 文本模型。可使用 `GPTTOIMAGE_MODEL_CATALOG` 指定另一个绝对 JSON 文件，但同样应用 OpenAI 模型过滤。显式模型不会被替换。

自动调用成功时，代理在 MCP 结果的 `_meta.gpttoimage` 中记录 `selected_model` 和 `selection=codex_openai_model_cache`；客户端不一定展示该元数据。

### `health`

无参数：

```json
{}
```

它检查所选账号的认证加载和必要刷新。返回状态会包含：

```json
{
  "auth_source": "codexID_account_pool",
  "check_scope": "credential_load_or_refresh; image generation not tested"
}
```

`health` 不返回账号源路径或 Token，也不检查剩余额度。它可能触发认证刷新与安全写回，所以不是严格的无状态请求。

## PowerShell 生图包装器

默认入口：

```text
D:\CodexTools\gpttoimage-session\generate-current-account.ps1
```

| 参数 | 类型 | 必填 | 默认值/限制 |
| --- | --- | --- | --- |
| `-Prompt` | string | 是 | 非空 |
| `-Out` | string | 是 | 绝对 `.png` 路径 |
| `-Size` | string | 否 | `1024x1024` |
| `-Quality` | string | 否 | `high` |
| `-Reference` | string[] | 否 | 最多 8 个 |
| `-DryRun` | switch | 否 | 只扫描和校验 |
| `-AccountDirectory` | string | 否 | `D:\CodexTools\codexID` |
| `-AccountFile` | string | 否 | 限定一个绝对 TXT/JSON 文件 |
| `-AccountIndex` | int | 否 | 从 1 开始，必须与 `-AccountFile` 同用 |
| `-QueueTimeoutSeconds` | int | 否 | `600` |
| `-RuntimeDirectory` | string | 否 | `%LOCALAPPDATA%\gpttoimage\session-runtime` |
| `-NodePath` | string | 否 | 从 PATH 解析 `node.exe` |
| `-BridgeCliPath` | string | 否 | 共享 LocalAppData Bridge |

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File D:\CodexTools\gpttoimage-session\generate-current-account.ps1 `
  -Prompt "产品摄影，无文字无水印" `
  -Out D:\Images\product.png `
  -Quality low
```

精确账号：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File D:\CodexTools\gpttoimage-session\generate-current-account.ps1 `
  -Prompt "产品摄影，无文字无水印" `
  -Out D:\Images\product-account-2.png `
  -AccountFile D:\CodexTools\codexID\accounts.txt `
  -AccountIndex 2
```

成功时 stdout 为一行紧凑 JSON，包括 `ok`、`file`、`bytes`、`latency_ms`、`auth_update`、`attempts`、`retry_used` 和 `pool_valid_accounts`，不包含账号身份。

## PowerShell 对话包装器

默认入口：

```text
D:\CodexTools\gpttoimage-session\chat-current-account.ps1
```

`-RequestPath` 必须指向绝对 UTF-8 JSON 文件：

```json
{
  "messages": [
    { "role": "system", "content": "回答简短" },
    { "role": "user", "content": "解释这个项目的用途" }
  ],
  "model": "gpt-5.6-sol"
}
```

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File D:\CodexTools\gpttoimage-session\chat-current-account.ps1 `
  -RequestPath D:\Requests\gpttoimage-chat.json
```

`system` 和 `developer` 消息合并为 Bridge system 文本；其他非空消息按角色合并为 prompt。此独立入口不读取 Codex 模型缓存，省略 `model` 时使用 Bridge 默认值。

## 账号池行为

- MCP 每次派发最多等待账号 20 秒，只尝试一个账号。
- 独立包装器默认等待 600 秒，自动模式最多尝试两个不同账号。
- `AccountFile + AccountIndex` 是精确选择，不换号。
- 同一账号串行，不同账号可以并发。
- 增删账号文件后无需重启 Codex。
- 不按模型、额度、订阅等级或任务类型预选账号。

失败时调用方不得自行读取账号文件、扩大重试范围或改用其他认证源。完整安全边界见 [SECURITY.md](../SECURITY.md)。
