<p align="center">
  <img src="assets/icon/JHenTai_512.png" width="104" alt="JHenTai-Babel 图标">
</p>

<h1 align="center">JHenTai-Babel</h1>

<p align="center">
  在 JHenTai 阅读器里翻译漫画、标题和评论。点一下「译」，在原图上对照阅读。
</p>

<p align="center">
  <a href="https://github.com/cyreneEGO093/JHenTai-Babel/releases">下载版本</a> ·
  <a href="docs/ocr-manga-comparison.zh-CN.md">日漫 OCR 实测</a> ·
  <a href="PRIVACY.bilingual.md">隐私说明</a> ·
  <a href="BUILDING.md">从源码构建</a>
</p>

**JHenTai-Babel** 是 JHenTai 的非官方双语阅读版，原名「JHenTai · 双语轻译」。可以框选一个气泡，也可以翻译整张图。译文叠在原图上，位置、大小和透明度都能调整，源文件保持原样。

## Android 默认在手机上识字

> [!IMPORTANT]
> **从预览版 3 起，Android 新安装默认使用「本地 OCR + 文本翻译」。** 应用不会把图片、图片地址或文字坐标发给翻译服务。只支持文本输入的模型也能用。识字可离线，翻译需要调用你配置的 API，可能产生费用。
>
> **从旧版升级**会沿用已保存的图片翻译方式。如果之前保存过「视觉模型」，请在 **设置 → 双语轻译 · BYOK → 图片翻译方式** 切换到本地 OCR 并保存。Windows 仍使用视觉模型。

### 一页漫画怎样变成译文

1. **手机识字和定位。** 阅读器取出当前页面或框选区域。Android 端用 ONNX Runtime 运行 **PP-OCRv6 small** 的检测和识别模型，得到文字和位置。遇到高分辨率图片会分块处理，再把坐标映射回原图。
2. **手机整理对白。** 对于以竖排为主的日漫，应用会合并相邻文字列，并参考分镜之间的留白推断阅读顺序。应用在每批请求中给对白编号，坐标保留在本地。这些框标记的是文字区域，未必与气泡轮廓重合。
3. **文本模型翻译。** 应用按批发送编号和原文，每批最多 4 段、合计最多 1,200 个字符。请求还包含目标语言、提示词、作品背景和术语表。开启「沿用前文和角色译名」后，应用还会附带近期对白和译名。
4. **手机把译文放回原位。** 阅读器用返回的编号找到原来的文字框，按框大小排版。明显重叠或紧邻且对齐的译文会合并显示，可以随时点「分开显示」。原图保持不变。

例如，手机在画面右上角识别出「おはよう」，会把这段对白记为第 0 项。下面是一次请求和回复里的对白内容，省略了提示词和 API 参数。

| 方向 | 对白数据 |
| --- | --- |
| 手机 → 文本模型 | `[{"id":0,"text":"おはよう"}]` |
| 文本模型 → 手机 | `{"translations":[{"id":0,"translated":"早上好"}]}` |

**模型未下载、校验失败或识别失败时，应用不会自动改用视觉模型上传图片。** 小字、手写字或跨分镜的对白可能漏识或排错顺序，可以先框选重试。需要模型理解画面时，可手动切换到视觉模式，翻译服务会收到压缩后的整图或选区。

[Android 识别引擎](android/app/src/main/kotlin/io/github/cyreneego093/jhentai/bilingual/LocalOcrChannel.kt) · [分块与坐标映射](lib/src/translation/local_ocr.dart) · [竖排分组与排序](lib/src/translation/manga_layout.dart) · [文本翻译请求](lib/src/translation/translation_client.dart) · [译文合框](lib/src/translation/dialogue_groups.dart) · [隐私说明](PRIVACY.bilingual.md)

## 下载与安装

| 平台 | 已发布的预览版 | 安装方式 |
| --- | --- | --- |
| Android arm64 | [8.0.18 · 预览版 3](https://github.com/cyreneEGO093/JHenTai-Babel/releases/tag/v8.0.18-babel.3) | 下载 `android-arm64.apk` 结尾的文件。沿用双语版包名和签名，可直接覆盖 GitHub 预览版 1、2。 |
| Windows x64 | [8.0.18 · 预览版 2](https://github.com/cyreneEGO093/JHenTai-Babel/releases/tag/v8.0.18-babel.2) | 将 `windows-x64.zip` 完整解压到新目录，运行 `JHenTai-Babel.exe`。 |

本版同步[上游 8.0.18](https://github.com/jiangtian616/JHenTai/releases/tag/v8.0.18)，包含归档解锁和阅读手势修复。下载页的 `SHA256SUMS.txt` 可用于核对文件，源码、第三方许可和依赖源码在同一发行页。

## 第一次翻译

1. 在 **设置 → 双语轻译 · BYOK** 填入 API 地址、API Key 和目标语言。默认地址为 `https://openrouter.ai/api/v1`，也支持兼容 OpenAI Chat Completions 的服务。
2. 点「文本模型」右侧的列表图标搜索并选择模型，或手动填写模型 ID。**Android 本地 OCR 模式下，图片模型可以留空。**
3. Android 首次使用本地 OCR 时，点 **下载／校验模型**，联网下载约 30 MB 的检测和识别模型。文件来自 ModelScope，应用会校验 SHA-256。Windows 或选择视觉模式的 Android 用户请改为填写支持图片输入的「图片模型」。
4. 点「保存设置」，打开漫画，点 **译 → 框选** 圈住一段对白，或点「整图」翻译当前页。

## 阅读时怎么用

| 想做什么 | 操作 |
| --- | --- |
| 翻译当前图片 | 点「整图」。如果对白密集，改用「框选」分几次翻译。 |
| 查看挤在一起的对白 | 默认合并重叠或紧邻且对齐的译框。点「分开显示」可在本次阅读的当前页取消合并，点「合并近框」恢复。进入「调整」会临时拆开原框。 |
| 移开挡住画面的译文 | 点「调整」，拖动译文框或缩放手柄。点「重置框位」可撤销位置调整。 |
| 统一角色译名 | 开启「沿用前文和角色译名」，从前文提取人名。手动术语表中的 `原文 = 固定译名` 优先。 |
| 边看边译 | 点「预翻后续」，确认后按顺序翻译接下来的最多 3 张，跳过已译图片。 |
| 下次接着读 | 开启「在本机保留译文」。重开作品时恢复原文、译文和手动框位。 |
| 导出漫画 | 点「导出 CBZ」，将有译文的图片按原页码保存成漫画压缩包。导出不调用翻译服务。 |
| 翻译标题或评论 | 点「翻译文本」，或选中文字后长按、右键选择「翻译选中文本」。 |
| 删除当前图片的结果 | 点「清空译文」。只想看原画时用「原图」，切回来无需再次请求。 |

> [!IMPORTANT]
> **「整页翻译」会依次处理当前作品的全部图片，包括尚未浏览的图片。** 这会增加下载流量和 API 费用。可以随时停止。前文参考和本机保存默认关闭。开启前文参考会向翻译服务附带近期对白与译名，开启本机保存会在应用目录中明文保存译文缓存。

## 日漫竖排识别效果

Android 使用 **PP-OCRv6 small**。新版按竖排方向合并相邻文字列，利用分镜之间的留白推断阅读顺序。遮罩取色、自动换行和字号适配在两个平台上都可用。

| 样本 | Android 原生识别均时 / 页 | 字错率 | 单框定位达标 | 阅读顺序正确对数 |
| --- | ---: | ---: | ---: | ---: |
| 黑白漫画 6 页，改进前 | 1.10 秒 | 0.35% | 8/43 | 120/135 |
| 黑白漫画同 6 页，新版 | 0.81 秒 | 0.35% | 42/43 | 131/135 |
| 新增彩色漫画 5 页，新版 | 1.22 秒 | 2.39% | 17/18 | 26/26 |

时间不含翻译、界面和 Dart 排版。单框标准按人工标注的对白文字范围计算。小字、拟声词、斜向对白和复杂跨格场景仍可能识别或排序错误。PaddleOCR-VL-1.8 仅用于离线对照。

[测试方法、逐页结果和两款 OCR 对照](docs/ocr-manga-comparison.zh-CN.md) · [模型来源与校验值](LICENSES/local-ocr/README.md)

## 更多说明

- [详细使用指南](https://github.com/cyreneEGO093/JHenTai-Babel/blob/main/README.bilingual.md)涵盖工具栏、提示词、批量任务、请求限制和重试。
- [构建与测试](BUILDING.md)列出固定版本的 Flutter、Android 和 Windows 工具链。应用不会自动更新，可从「关于 → 手动下载本衍生版」进入发行页。
- 本项目基于 [JHenTai](https://github.com/jiangtian616/JHenTai) 和 [Bilingual Lite](https://github.com/cyreneEGO093/bilingual-lite)，组合衍生版按 [GPL-3.0-only](LICENSE) 分发。上游 JHenTai 保留 Apache-2.0 许可。详见 [NOTICE](NOTICE) 与[第三方许可记录](LICENSES/REVIEW.md)。

这是个人自用的实验项目。本衍生版通过 vibe coding 开发，不保证可靠性、翻译准确性或后续维护。上游及第三方代码保留原作者署名。本项目与上游维护者、OpenRouter 和模型供应商均无隶属关系。请将衍生版问题反馈到[本仓库](https://github.com/cyreneEGO093/JHenTai-Babel/issues)。
