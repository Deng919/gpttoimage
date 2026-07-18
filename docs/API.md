# Codex MCP 调用文档

本文档对应本项目固定安装的 `chatgpt-bridge@0.3.0`。安装并重启 Codex 后，MCP 服务名为 `chatgpt_bridge`，提供 `generate_image`、`chat` 和 `health` 三个工具。

在 Codex 对话中通常不需要手写 JSON；清楚描述“调用 `chatgpt_bridge` 的哪个工具”和参数即可。下面的 JSON 仅用于准确说明参数结构。

## Cockpit 动态账号包装器

本机安装 `install-cockpit-wrapper.ps1` 后，可通过以下入口让每次生图都重新读取当前 Cockpit 账号：

```text
D:\CodexTools\gpttoimage-session\generate-current-account.ps1
```

| 参数 | 类型 | 必填 | 默认值/限制 | 说明 |
| --- | --- | --- | --- | --- |
| `-Prompt` | string | 是 | 非空 | 生图提示词，通过 stdin 发送给 Bridge，不包含认证信息。 |
| `-Out` | string | 是 | 绝对 `.png` 路径 | 输出文件；父目录由 Bridge 创建。 |
| `-Size` | string | 否 | `1024x1024` | `1024x1024`、`1024x1536`、`1536x1024` 或 `auto`。 |
| `-Quality` | string | 否 | `high` | `low`、`medium`、`high` 或 `auto`。 |
| `-Reference` | string[] | 否 | 最多 8 个 | 绝对本地文件路径、HTTP(S) URL 或 data URL；本地文件必须位于同一磁盘根目录。多图时传 PowerShell 数组。 |
| `-DryRun` | switch | 否 | 关闭 | 只校验 Cockpit 文件和参数，不调用上游，也不创建输出图片。 |

默认依赖路径：

```text
Cockpit: D:\CodexTools\codexID\codexID.txt
Node: C:\Users\xun\AppData\Local\Programs\nodejs\node.exe
Bridge: D:\Desktop\AI\chatgpt-bridge\node_modules\chatgpt-bridge\dist\cli.js
Runtime auth: %LOCALAPPDATA%\gpttoimage\session-runtime
```

调用示例：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File D:\CodexTools\gpttoimage-session\generate-current-account.ps1 `
  -Prompt "一只橙猫坐在未来感图书馆中，柔和电影光，无文字无水印" `
  -Out D:\Downloads\gpttoimage-tests\orange-cat.png `
  -Size 1024x1024 `
  -Quality low
```

成功时脚本只向 stdout 写一行紧凑 JSON，例如：

```json
{"ok":true,"file":"D:\\Downloads\\gpttoimage-tests\\orange-cat.png","bytes":123456,"latency_ms":12345,"revised_prompt":null,"auth_update":"Unchanged"}
```

`auth_update` 可能为 `Unchanged`、`Updated` 或 `SkippedSourceChanged`。这些状态不含账号、邮箱或 token。失败时脚本向 stderr 写安全错误 JSON，并返回非零退出码。

每次调用在读取 Cockpit 文件前获取按文件路径命名的 Windows mutex，因此同一账号文件的并发生图会串行执行。Bridge 刷新认证后，包装器验证新 token 的账号一致性并原子写回；如果源文件已经被替换，则不写回。

多张本地参考图示例：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -Command `
  "& 'D:\CodexTools\gpttoimage-session\generate-current-account.ps1' `
  -Prompt '结合两张参考图的主体和光影' `
  -Out 'D:\Downloads\generated-images\result.png' `
  -Reference @('D:\Downloads\references\front.png','D:\Downloads\references\style.jpg')"
```

包装器会把 Bridge 子进程的工作目录设置为本地参考图的最小公共目录，使上游的附件根目录限制能够正确放行这些文件。不同磁盘根目录（例如同时使用 `C:\...` 和 `D:\...`）不能放在同一次调用中。

## `generate_image`

通过 ChatGPT OAuth 生成一张图片，并把 PNG 写入本机磁盘。

| 参数 | 类型 | 必填 | 默认值/限制 | 说明 |
| --- | --- | --- | --- | --- |
| `prompt` | string | 是 | 非空 | 画面描述；建议写清主体、环境、构图、光线、材质和不希望出现的内容。 |
| `out` | string | 否 | 当前进程目录下的时间戳 PNG | 输出 PNG 路径。建议使用绝对路径，避免无法确定 Codex 启动目录。 |
| `size` | string | 否 | `1024x1024` | 允许 `1024x1024`、`1024x1536`、`1536x1024`、`auto`。 |
| `quality` | string | 否 | `high` | 允许 `low`、`medium`、`high`、`auto`。质量越高通常越慢。 |
| `references` | string[] | 否 | 无，最多 8 个 | 本地路径、URL 或 data URL；用于影响风格和构图。 |

参数示例：

```json
{
  "prompt": "电影感雨夜重庆街景，湿润路面反射霓虹，远处轻雾，广角构图，无文字无水印",
  "out": "D:\\Images\\chongqing-night.png",
  "size": "1536x1024",
  "quality": "high",
  "references": []
}
```

Codex 对话示例：

```text
调用 chatgpt_bridge.generate_image：生成电影感雨夜重庆街景，湿润路面反射霓虹，远处轻雾，无文字无水印；size 用 1536x1024，quality 用 high，保存到 D:\Images\chongqing-night.png。完成后告诉我绝对路径。
```

成功返回为 MCP 文本内容，其中包括 `Image saved to <绝对路径>`，以及类似以下摘要：

```json
{
  "ok": true,
  "file": "D:\\Images\\chongqing-night.png",
  "latency_ms": 12345,
  "bytes": 1234567,
  "revised_prompt": null
}
```

### 使用参考图

```text
调用 chatgpt_bridge.generate_image，以 D:\References\product.png 为 references，保持产品外形和主色，改成黑色影棚中的高级商业摄影；size=1024x1024，quality=high，输出到 D:\Images\product-studio.png。
```

`references` 主要用于风格和构图引导，不保证像专业图层编辑软件一样逐像素保留。路径必须对本机运行的 MCP 进程可读。

## `chat`

通过 ChatGPT 订阅发送消息，返回纯文本答复；支持可选的图片和文本附件。

| 参数 | 类型 | 必填 | 默认值/限制 | 说明 |
| --- | --- | --- | --- | --- |
| `prompt` | string | 是 | 非空 | 用户消息。 |
| `system` | string | 否 | 无 | 可选的系统/开发者指令。 |
| `model` | string | 否 | `gpt-5.2` | 上游模型 ID；是否可用取决于账户和上游服务。 |
| `attachments` | string[] | 否 | 无 | 本地路径或 URL。图片作为视觉输入；`.md`、`.txt`、`.json` 等作为文本上下文。每个最大 25 MiB，合计最大 100 MiB。 |

参数示例：

```json
{
  "prompt": "比较两张界面截图，列出最明显的五处视觉差异。",
  "system": "回答简洁，按严重程度排序。",
  "model": "gpt-5.2",
  "attachments": [
    "D:\\Screenshots\\before.png",
    "D:\\Screenshots\\after.png"
  ]
}
```

Codex 对话示例：

```text
调用 chatgpt_bridge.chat，比较 D:\Screenshots\before.png 和 D:\Screenshots\after.png，按严重程度列出五处视觉差异。
```

成功时返回一段 MCP 文本内容。工具不会自动把答复保存为文件；需要文件时，应继续让 Codex 把返回文字写入明确路径。

## `health`

无参数，检查桥接版本、OAuth 状态和上游地址。

```json
{}
```

Codex 对话示例：

```text
调用 chatgpt_bridge.health，只返回 ok、version、OAuth 剩余秒数和异常信息。
```

成功状态通常包含：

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

`health` 可能显示认证文件路径，但不会返回 token 内容。`ok: false` 时通常还会给出登录修复建议。

## 在其他 Codex 对话中直接使用

可以复制下面这段作为新对话的第一条消息：

```text
本机已经配置 chatgpt_bridge MCP。先调用 health；若 ok=true，则调用 generate_image。生成参数：prompt="一只橙猫坐在未来感图书馆中，柔和电影光，无文字无水印"，size="1024x1024"，quality="high"，out="D:\Images\orange-cat.png"。不要改用其他生图工具，最后返回文件绝对路径。
```

如果 Codex 看不到工具，先运行仓库根目录的 `verify.ps1`，然后完全重启 Codex。
