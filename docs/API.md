# gpttoimage 调用接口文档

本文档说明两套不同接口。先选择路线，再复制对应示例；不要把 Cockpit 参数传给 MCP，也不要用 MCP 的 `health` 判断 Cockpit 账号状态。

| 路线 | 生图入口 | 账号来源 | 适用条件 |
| --- | --- | --- | --- |
| Cockpit 账号池 | PowerShell `generate-current-account.ps1` | `D:\CodexTools\codexID\*.txt`、`*.json` | 本地订阅账号池或显式 Cockpit 账号生图 |
| Codex MCP | `chatgpt_bridge.generate_image` | `%USERPROFILE%\.codex\auth.json` | 用户明确要求 MCP，或需要 MCP 工具 |

`chat` 和 `health` 只存在于 Codex MCP 路线。完整选择规则见 [架构说明](ARCHITECTURE.md)。

## 接口 A：Cockpit 账号池包装器

### 调用入口

安装 `install-cockpit-wrapper.ps1` 后，默认入口为：

```text
D:\CodexTools\gpttoimage-session\generate-current-account.ps1
```

包装器直接运行 Bridge `image` CLI，不经过 Codex MCP。它每次扫描账号池，等待期间也会重扫，所以增删 TXT/JSON 后无需重启 Codex。

当前入口脚本的默认依赖：

```text
Cockpit pool: D:\CodexTools\codexID\*.txt and *.json
Node: C:\Users\xun\AppData\Local\Programs\nodejs\node.exe
Bridge: D:\Desktop\AI\chatgpt-bridge\node_modules\chatgpt-bridge\dist\cli.js
Runtime auth: %LOCALAPPDATA%\gpttoimage\session-runtime
```

这些是 Cockpit 入口脚本的默认值，不是 `install.ps1` 的 MCP 默认安装位置。

### 参数

| 参数 | 类型 | 必填 | 默认值/限制 | 说明 |
| --- | --- | --- | --- | --- |
| `-Prompt` | string | 是 | 非空 | 生图提示词，通过 stdin 发送给 Bridge。 |
| `-Out` | string | 是 | 绝对 `.png` 路径 | 输出文件；不能使用相对路径。 |
| `-Size` | string | 否 | `1024x1024` | `1024x1024`、`1024x1536`、`1536x1024` 或 `auto`。 |
| `-Quality` | string | 否 | `high` | `low`、`medium`、`high` 或 `auto`。 |
| `-Reference` | string[] | 否 | 最多 8 个 | 绝对本地路径、HTTP(S) URL 或 data URL。多图必须传 PowerShell 数组。 |
| `-DryRun` | switch | 否 | 关闭 | 扫描并校验账号池；不检查 Bridge 连通性、不调用上游、不创建图片。 |
| `-AccountDirectory` | string | 否 | `D:\CodexTools\codexID` | 非递归扫描第一层 `*.txt` 和 `*.json`。 |
| `-AccountFile` | string | 否 | 无 | 只从指定绝对 TXT 或 JSON 路径选择；旧 `-CockpitPath` 是兼容别名。 |
| `-AccountIndex` | int | 否 | 无，从 1 开始 | 与 `-AccountFile` 同用，精确选择数组项；显式账号失败时不换号。 |
| `-QueueTimeoutSeconds` | int | 否 | `600` | 全部有效账号繁忙时的最长排队时间。 |
| `-RuntimeDirectory` | string | 否 | `%LOCALAPPDATA%\gpttoimage\session-runtime` | 账号哈希隔离目录的根路径。 |

本地参考图必须存在，并且同一次调用中的本地文件必须位于同一文件系统根目录。URL 和 data URL 不受此限制。

### 校验账号池

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File D:\CodexTools\gpttoimage-session\generate-current-account.ps1 `
  -Prompt "dry-run" `
  -Out D:\Downloads\gpttoimage-tests\dry-run.png `
  -DryRun
```

`-DryRun` 成功结果只包含非秘密状态，例如：

```json
{"ok":true,"dry_run":true,"files_scanned":3,"valid_accounts":5,"invalid_files":1,"invalid_entries":2,"duplicate_accounts":1}
```

扫描不递归子目录。malformed 文件整体计入 `invalid_files`；有效数组中的坏项只计入 `invalid_entries`；重复内部账号只加入池一次。

### 生成图片

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File D:\CodexTools\gpttoimage-session\generate-current-account.ps1 `
  -Prompt "一只橙猫坐在未来感图书馆中，柔和电影光，无文字无水印" `
  -Out D:\Downloads\gpttoimage-tests\orange-cat.png `
  -Size 1024x1024 `
  -Quality low
```

成功时 stdout 只有一行紧凑 JSON：

```json
{"ok":true,"file":"D:\\Downloads\\gpttoimage-tests\\orange-cat.png","bytes":123456,"latency_ms":12345,"revised_prompt":null,"auth_update":"Unchanged","attempts":1,"retry_used":false,"pool_valid_accounts":5}
```

`auth_update` 可能为：

- `Unchanged`：Bridge 没有轮换认证。
- `Updated`：已验证并把刷新后的认证字段原子写回原 Cockpit 文件。
- `SkippedSourceChanged`：调用期间账号文件已被替换，为避免覆盖新账号而跳过写回。

这些状态不包含账号、邮箱、源文件名、索引或认证内容。自动模式首次失败且输出不存在时，会排除该账号并换号重试一次；已有输出、第二次失败或显式 `AccountFile + AccountIndex` 时停止。失败时 stderr 返回脱敏错误 JSON，调用方不得继续切换到 MCP 或其他服务。

### 显式文件或账号

只限制到一个文件，但仍可在文件中的有效账号间自动调度：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File D:\CodexTools\gpttoimage-session\generate-current-account.ps1 `
  -Prompt "产品摄影，无文字无水印" `
  -Out D:\Images\product.png `
  -AccountFile D:\CodexTools\codexID\accounts.txt
```

精确选择数组第 2 项：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File D:\CodexTools\gpttoimage-session\generate-current-account.ps1 `
  -Prompt "产品摄影，无文字无水印" `
  -Out D:\Images\product-account-2.png `
  -AccountFile D:\CodexTools\codexID\accounts.txt `
  -AccountIndex 2
```

### 多参考图

必须使用 `-Command` 和 PowerShell 数组：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -Command `
  "& 'D:\CodexTools\gpttoimage-session\generate-current-account.ps1' `
  -Prompt '保持第一张的主体，采用第二张的光影' `
  -Out 'D:\Downloads\generated-images\result.png' `
  -Size 1024x1536 `
  -Quality high `
  -Reference @('D:\References\subject.png','D:\References\lighting.jpg')"
```

不同内部账号拥有独立 mutex 和运行目录，可以并行。相同账号即使重复出现在不同文件中仍串行。刷新写回另有短文件锁，因此同一 TXT/JSON 中不同账号可以并行生图并依次合并更新。包装器把 Bridge 子进程工作目录设为本地参考图的最小公共目录。

## 接口 B：Codex MCP

本项目固定安装 `chatgpt-bridge@0.3.0`，并在 Codex 与 Bridge 之间安装动态 MCP 代理。MCP 服务名为 `chatgpt_bridge`，认证源是 `%USERPROFILE%\.codex\auth.json`。安装或修改配置后必须完全重启 Codex。

### `chatgpt_bridge.generate_image`

生成一张图片并保存为 PNG。

| 参数 | 类型 | 必填 | 默认值/限制 | 说明 |
| --- | --- | --- | --- | --- |
| `prompt` | string | 是 | 非空 | 画面描述。 |
| `out` | string | 否 | 当前进程目录下的时间戳 PNG | 建议始终使用绝对路径。 |
| `size` | string | 否 | `1024x1024` | `1024x1024`、`1024x1536`、`1536x1024` 或 `auto`。 |
| `quality` | string | 否 | `high` | `low`、`medium`、`high` 或 `auto`。 |
| `references` | string[] | 否 | 最多 8 个 | 本地路径、URL 或 data URL。 |

参数结构：

```json
{
  "prompt": "电影感雨夜重庆街景，湿润路面反射霓虹，远处轻雾，无文字无水印",
  "out": "D:\\Images\\chongqing-night.png",
  "size": "1536x1024",
  "quality": "high",
  "references": []
}
```

Codex 指令：

```text
只调用 chatgpt_bridge.generate_image，不要执行 Cockpit 包装器。prompt="电影感雨夜重庆街景，湿润路面反射霓虹，远处轻雾，无文字无水印"，size="1536x1024"，quality="high"，out="D:\Images\chongqing-night.png"。完成后返回绝对路径。
```

成功返回的 MCP 文本包括 `Image saved to <绝对路径>` 和结果摘要：

```json
{
  "ok": true,
  "file": "D:\\Images\\chongqing-night.png",
  "latency_ms": 12345,
  "bytes": 1234567,
  "revised_prompt": null
}
```

参考图主要用于风格和构图引导，不保证逐像素保留。MCP 进程必须能够读取本地路径。

### `chatgpt_bridge.chat`

通过 ChatGPT 订阅发送消息并返回纯文本答复；可附带图片和文本附件。

| 参数 | 类型 | 必填 | 默认值/限制 | 说明 |
| --- | --- | --- | --- | --- |
| `prompt` | string | 是 | 非空 | 用户消息。 |
| `system` | string | 否 | 无 | 可选系统或开发者指令。 |
| `model` | string | 否 | 动态选择 | 省略时由代理从当前 Codex 模型目录选择；明确传入时严格使用该值。 |
| `attachments` | string[] | 否 | 每个 25 MiB，合计 100 MiB | 本地路径或 URL；支持图片和文本文件。 |

```json
{
  "prompt": "比较两张界面截图，列出最明显的五处视觉差异。",
  "system": "回答简洁，按严重程度排序。",
  "attachments": [
    "D:\\Screenshots\\before.png",
    "D:\\Screenshots\\after.png"
  ]
}
```

通常应省略 `model`。代理每次调用都会重新读取当前 Codex 模型目录，按可见、API 可用、文本能力和优先级筛选候选；只有上游明确返回“该模型不支持 ChatGPT Codex 账号”时，才尝试下一个候选。认证、额度、限流、附件、超时和普通上游错误不会触发换模型。

如果用户明确给出 `model`，调用方必须原样传递。代理不会替换或重试显式模型，Agent 也不应在工具外再实现一层模型回退。目录缺失、损坏或没有合格模型时，省略模型的调用会安全失败，不会退回 Bridge 内置的旧默认值。

工具不会自动把答复保存为文件。需要文件时，应另行让 Codex 把返回文字写入明确路径。

### `chatgpt_bridge.health`

无参数，用于检查 MCP Bridge 版本、OAuth 状态和上游地址：

```json
{}
```

典型成功状态：

```json
{
  "ok": true,
  "version": "0.3.0",
  "auth": {
    "source_path": "C:\\Users\\<user>\\.codex\\auth.json",
    "expires_in_seconds": 1234
  },
  "upstream": "<upstream URL>"
}
```

`health` 可能显示认证文件路径，但不返回 token。它只检查 MCP 认证，不能证明 Cockpit 账号池有效。

## 在其他 Codex 对话中调用

### 使用 Cockpit 账号池生图

```text
使用本机 Cockpit 账号池自动选择空闲账号生图。不要调用 chatgpt_bridge.generate_image 或其他生图服务。执行 D:\CodexTools\gpttoimage-session\generate-current-account.ps1，Prompt="一只橙猫坐在未来感图书馆中，柔和电影光，无文字无水印"，Out="D:\Images\orange-cat.png"，Size="1024x1024"，Quality="high"。只允许包装器按契约换号重试一次；不要读取或输出任何账号身份与认证内容，最后只返回结果状态和绝对路径。
```

### 指定 MCP 生图

```text
本机已配置 chatgpt_bridge MCP。只调用 chatgpt_bridge.health；若 ok=true，再调用 chatgpt_bridge.generate_image。prompt="一只橙猫坐在未来感图书馆中，柔和电影光，无文字无水印"，size="1024x1024"，quality="high"，out="D:\Images\orange-cat.png"。不要执行 Cockpit 包装器或改用其他生图服务，最后返回绝对路径。
```

### MCP 对话（动态模型）

```text
只调用 chatgpt_bridge.chat，不要执行 Cockpit 包装器。省略 model，让已安装代理从当前 Codex 模型目录动态选择；不要自行添加模型回退循环。prompt="用三点概括这份说明"。
```

若 MCP 工具不可见，运行仓库根目录的 `verify.ps1` 并完全重启 Codex。若 Cockpit 包装器报错，先运行同一包装器的 `-DryRun`；不要用 `verify.ps1` 代替 Cockpit 检查。
