# 可复制的 Codex 提示词

本项目有 Cockpit 账号池和 Codex MCP 两条路线。以下每个示例都明确指定入口；不要删除其中的路线约束，否则 AI 可能使用错误认证源。

输出路径请替换为自己的绝对路径。完整参数见 [调用接口文档](../docs/API.md)，路线边界见 [架构说明](../docs/ARCHITECTURE.md)。

## Cockpit 账号池路线

这组示例使用：

```text
D:\CodexTools\gpttoimage-session\generate-current-account.ps1
```

它每次扫描 `D:\CodexTools\codexID\*.txt` 和 `*.json`，自动选择空闲账号；不同账号可并行，同一账号串行。不要调用 `chatgpt_bridge.generate_image` 或改用其他生图服务。

### 先校验账号池

```text
只执行 Cockpit 账号池包装器的 -DryRun：D:\CodexTools\gpttoimage-session\generate-current-account.ps1，Prompt="dry-run"，Out="D:\Downloads\gpttoimage-tests\dry-run.png"。不要调用 chatgpt_bridge，不要读取或输出 token、邮箱、账号 ID、session、源文件名或认证内容；只返回 ok、dry_run、files_scanned、valid_accounts、invalid_files、invalid_entries 和 duplicate_accounts。
```

`-DryRun` 不调用上游，也不检查 Bridge 连通性。

### 方形图片

```text
使用 Cockpit 账号池自动选择空闲账号生图。不要调用 chatgpt_bridge.generate_image。执行 D:\CodexTools\gpttoimage-session\generate-current-account.ps1，Prompt="一只橙猫坐在未来感图书馆中，柔和电影光，居中构图，细腻毛发，无文字无水印"，Out="D:\Images\orange-cat.png"，Size="1024x1024"，Quality="high"。不要输出任何账号身份或认证信息；完成后只返回结果状态和绝对路径。
```

### 横版图片

```text
使用 Cockpit 账号池自动生图，不要调用 MCP。Prompt="雨夜重庆山城街道，霓虹倒影，轻雾，电影宽银幕构图，真实摄影质感，无文字无水印"，Out="D:\Images\chongqing-wide.png"，Size="1536x1024"，Quality="high"。通过 D:\CodexTools\gpttoimage-session\generate-current-account.ps1 执行；只允许包装器按契约换号重试一次，最终失败时报告脱敏错误，不要改用其他服务。
```

`1536x1024` 接近 3:2，并非精确 16:9；严格 16:9 需要生成后裁剪。

### 竖版海报

```text
使用 Cockpit 账号池包装器生图，不要调用 chatgpt_bridge.generate_image。Prompt="未来城市中的红色机甲角色，全身站姿，低机位，强烈轮廓光，海报构图，背景简洁，无标题无水印"，Out="D:\Images\mecha-poster.png"，Size="1024x1536"，Quality="high"。完成后返回绝对路径。
```

### 单张参考图

```text
使用 Cockpit 账号池包装器生图。Reference 使用 D:\References\product.png；Prompt="保持产品轮廓、材质和品牌主色，改成黑色影棚中的高级商业摄影，四分之三视角，柔和边缘光，无新增文字"；Out="D:\Images\product-studio.png"，Size="1024x1024"，Quality="high"。不要调用 MCP 或输出账号身份与认证信息。
```

### 多张参考图

```text
使用 Cockpit 账号池包装器，并通过 PowerShell -Command 把 Reference 作为数组传入：@('D:\References\character.png','D:\References\lighting.jpg')。Prompt="保持第一张的角色外形，采用第二张的光线氛围，生成半身电影肖像"，Out="D:\Images\character-lit.png"，Size="1024x1536"，Quality="high"。两张本地文件都在 D: 根目录下；不要调用 chatgpt_bridge.generate_image。
```

本地参考图最多 8 张，且同一次调用必须位于同一文件系统根目录。

### 显式指定文件中的账号

```text
使用 Cockpit 包装器，并精确选择 D:\CodexTools\codexID\accounts.txt 数组中的第 2 个账号：AccountFile="D:\CodexTools\codexID\accounts.txt"，AccountIndex=2。Prompt="极简玻璃音箱产品摄影，无文字无水印"，Out="D:\Images\speaker-explicit.png"，Size="1024x1024"，Quality="high"。这是显式账号请求，失败时不要切换其他账号、MCP 或生图服务。
```

## Codex MCP 路线

这组示例只调用 `chatgpt_bridge`，认证来自 `%USERPROFILE%\.codex\auth.json`。不要执行 Cockpit 包装器。

### MCP 健康检查

```text
只调用 chatgpt_bridge.health，不要执行 Cockpit 包装器。只告诉我 ok、version、OAuth 是否有效和脱敏异常；不要输出任何 token 或认证文件内容。
```

`health` 只代表 MCP 账号，不能检查 Cockpit 账号池。

### MCP 方形图片

```text
只调用 chatgpt_bridge.generate_image，不要执行 Cockpit 包装器。prompt="一只橙猫坐在未来感图书馆中，柔和电影光，居中构图，细腻毛发，无文字无水印"，size="1024x1024"，quality="high"，out="D:\Images\orange-cat-mcp.png"。完成后返回绝对路径。
```

### MCP 使用参考图

```text
只调用 chatgpt_bridge.generate_image，不要执行 Cockpit 包装器。references 使用 D:\References\product.png；prompt="保持产品轮廓、材质和品牌主色，改成黑色影棚中的高级商业摄影，四分之三视角，柔和边缘光，无新增文字"；size="1024x1024"，quality="high"，out="D:\Images\product-studio-mcp.png"。
```

### MCP 先检查再生图

```text
只使用 chatgpt_bridge MCP，不要执行 Cockpit 包装器。先调用 chatgpt_bridge.health；只有 ok=true 时才调用 chatgpt_bridge.generate_image。如果健康检查失败，停止并返回脱敏的 error 和 remedy。生图参数：prompt="极简白色桌面上的透明玻璃音箱，柔和自然光，产品摄影"，size="1536x1024"，quality="high"，out="D:\Images\speaker-mcp.png"。
```

### MCP 图片分析对话

```text
只调用 chatgpt_bridge.chat，不要执行 Cockpit 包装器。省略 model，让已安装代理从当前 Codex 模型目录动态选择；不要自行添加模型回退循环。prompt="分析这张产品图的构图、光线和材质表现，并给出五条可直接用于重新生图的改进建议"，attachments 使用 D:\Images\product.png，回答使用中文。
```

如果用户明确指定 `model`，必须把该值原样传给 `chatgpt_bridge.chat`；失败时不要擅自换成其他模型。

## 透明背景说明

两条路线都没有独立的透明背景参数。可以在提示词中要求“背景完全透明”，但必须在生成后检查 PNG 是否真的包含透明通道，不能保证每次成功。
