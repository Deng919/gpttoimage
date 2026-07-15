# 可复制的 Codex 提示词

以下示例假设已经安装并重启 Codex，且 `chatgpt_bridge` MCP 可用。输出路径请换成自己的绝对路径。

## 健康检查

```text
调用 chatgpt_bridge.health。只告诉我 ok、version、OAuth 是否有效；不要输出任何 token 或认证文件内容。
```

## 方形图片

```text
调用 chatgpt_bridge.generate_image：一只橙猫坐在未来感图书馆中，柔和电影光，居中构图，细腻毛发，无文字无水印。size=1024x1024，quality=high，out=D:\Images\orange-cat.png。完成后返回绝对路径。
```

## 横版 16:9 方向

```text
调用 chatgpt_bridge.generate_image：雨夜重庆山城街道，霓虹倒影，轻雾，电影宽银幕构图，真实摄影质感，无文字无水印。size=1536x1024，quality=high，out=D:\Images\chongqing-wide.png。
```

`1536x1024` 是工具支持的横版尺寸，比例接近 3:2，并非精确 16:9；需要严格 16:9 时可让 Codex 在生成后另行裁剪。

## 竖版海报方向

```text
调用 chatgpt_bridge.generate_image：未来城市中的红色机甲角色，全身站姿，低机位，强烈轮廓光，海报构图，背景简洁，无标题无水印。size=1024x1536，quality=high，out=D:\Images\mecha-poster.png。
```

## 透明背景主体

```text
调用 chatgpt_bridge.generate_image：单个复古机械键盘产品图，正视角，边缘清晰，均匀柔光，背景完全透明，不要阴影，不要文字。size=1024x1024，quality=high，out=D:\Images\keyboard-transparent.png。生成后检查 PNG 是否确有透明通道；若没有，请明确告诉我。
```

工具没有独立的透明背景参数，因此透明效果依赖模型理解，不能保证每次成功。

## 使用参考图

```text
调用 chatgpt_bridge.generate_image，把 D:\References\product.png 放进 references。保持产品轮廓、材质和品牌主色，改成黑色影棚里的高级商业摄影，四分之三视角，柔和边缘光，无新增文字。size=1024x1024，quality=high，out=D:\Images\product-studio.png。
```

## 多参考图

```text
调用 chatgpt_bridge.generate_image，references 使用 D:\References\character.png 和 D:\References\lighting.jpg。保持第一张的角色外形，采用第二张的光线氛围，生成半身电影肖像。size=1024x1536，quality=high，out=D:\Images\character-lit.png。
```

## 先检查再生图

```text
先调用 chatgpt_bridge.health。只有 ok=true 时才调用 chatgpt_bridge.generate_image；如果健康检查失败，停止并告诉我 error 和 remedy。生图内容：极简白色桌面上的透明玻璃音箱，柔和自然光，产品摄影。size=1536x1024，quality=high，out=D:\Images\speaker.png。
```

## 图片分析对话

```text
调用 chatgpt_bridge.chat，prompt 为“分析这张产品图的构图、光线和材质表现，并给出五条可直接用于重新生图的改进建议”，attachments 使用 D:\Images\product.png，回答使用中文。
```
