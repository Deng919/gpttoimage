# Codex 提示词示例

当前 MCP 和独立包装器都使用同一个 Cockpit 账号池。以下示例明确指定入口，避免 Codex 改用其他生图或认证服务。

## MCP 健康检查

```text
只调用 chatgpt_bridge.health。不要读取或输出账号文件、Token、邮箱、账号 ID、账号哈希或临时认证内容。说明 auth_source、ok 和 check_scope；不要把 health 成功解释为仍有生图额度。
```

## MCP 普通对话

```text
只调用 chatgpt_bridge.chat。省略 model，让已安装代理从 Codex 的 OpenAI models_cache.json 自动选择；不要自行添加账号或模型回退循环。prompt="用三点概括这份说明"，system="回答简洁"。
```

## MCP 指定模型对话

```text
只调用 chatgpt_bridge.chat，model="gpt-5.6-sol"，prompt="检查这段方案的风险"。模型必须原样传递；如果不支持就返回脱敏错误，不要更换模型、账号源或服务。
```

## MCP 方形生图

```text
只调用 chatgpt_bridge.generate_image。prompt="晨光窗台上的橘猫，旁边有蓝色咖啡杯，柔和电影光，无文字无水印"，out="D:\Images\orange-cat.png"，size="1024x1024"，quality="high"。输出文件必须是新路径；完成后返回绝对路径和文件大小。
```

## MCP 宽屏生图

```text
只调用 chatgpt_bridge.generate_image。prompt="雨夜重庆山城街道，霓虹倒影，轻雾，电影宽银幕构图，真实摄影质感，无文字无水印"，out="D:\Images\chongqing-wide.png"，size="1536x1024"，quality="high"。不要改用其他生图服务。
```

## MCP 竖版生图

```text
只调用 chatgpt_bridge.generate_image。prompt="未来主义时装肖像，垂直海报构图，柔和边缘光，无文字无水印"，out="D:\Images\fashion-portrait.png"，size="1024x1536"，quality="high"。
```

## MCP 参考图编辑

```text
只调用 chatgpt_bridge.generate_image。references=["D:\References\product.png"]，prompt="保持产品轮廓、材质和品牌主色，改成黑色影棚中的高级商业摄影，四分之三视角，柔和边缘光，不新增文字"，out="D:\Images\product-studio.png"，size="1024x1024"，quality="high"。
```

## 独立账号池生图

```text
使用 D:\CodexTools\gpttoimage-session\generate-current-account.ps1 生图，不调用其他生图服务。Prompt="极简玻璃音箱产品摄影，无文字无水印"，Out="D:\Images\speaker.png"，Size="1024x1024"，Quality="high"。只允许包装器按自身契约换一个不同账号重试；最终失败时返回脱敏错误。
```

## 独立包装器指定账号

```text
使用 D:\CodexTools\gpttoimage-session\generate-current-account.ps1，并精确选择 D:\CodexTools\codexID\accounts.txt 数组中的第 2 个账号：AccountFile="D:\CodexTools\codexID\accounts.txt"，AccountIndex=2。Prompt="极简玻璃音箱产品摄影，无文字无水印"，Out="D:\Images\speaker-account-2.png"。失败时不要切换账号或服务。
```

## 透明背景请求

```text
只调用 chatgpt_bridge.generate_image。prompt="单个蓝色陶瓷杯，背景完全透明，主体边缘干净，无阴影，无文字"，out="D:\Images\blue-cup-transparent.png"，size="1024x1024"，quality="high"。生成后检查 PNG 是否实际包含透明通道；不要仅根据提示词宣称透明成功。
```

当前账号池不会根据模型、订阅等级或剩余额度预选账号。任何示例失败后都不得读取账号文件或输出认证内容。
