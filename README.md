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

翻译需要你自己的 API Key（BYOK），服务商可能收费。**Android 可让图片留在手机上**，先在本地识别文字和位置，再把文字交给文本模型翻译。Windows 和 Android 也都可以直接用视觉模型看图翻译。

## 下载与安装

| 平台 | 已发布的预览版 | 安装方式 |
| --- | --- | --- |
| Android arm64 | [8.0.16 · 本地 OCR 实验版](https://github.com/cyreneEGO093/JHenTai-Babel/releases/tag/v8.0.16-bilingual.6-ocr.1) | 在 Assets 中选择以 `android-arm64.apk` 结尾的文件。可与上游应用共存。 |
| Windows x64 | [8.0.16 · 双语版](https://github.com/cyreneEGO093/JHenTai-Babel/releases/tag/v8.0.16-bilingual.5) | 完整解压 `windows-x64.zip`，在解压目录里运行 `jhentai_bilingual.exe`。 |

这两个预览版沿用旧名称和图标。**当前 `main` 为 `8.0.18-babel.1+341`**，已同步[上游 8.0.18](https://github.com/jiangtian616/JHenTai/releases/tag/v8.0.18)，包含归档解锁和阅读手势修复。要体验新版，请按[构建说明](BUILDING.md)编译。新版 Windows 程序名为 `JHenTai-Babel.exe`。

## 第一次翻译

1. 打开 **设置 → 双语轻译 · BYOK**。填入 API 地址、API Key、文本模型 ID 和目标语言。默认地址为 `https://openrouter.ai/api/v1`，也可以使用兼容 OpenAI Chat Completions 的服务。
2. 按下表选择**图片翻译方式**。模型 ID 以服务商提供的名称为准。可点「查询模型验证连接」，再点「保存设置」。
3. 打开漫画，点阅读器里的 **译 → 框选**，圈住一段对白。看到译文后，点「原图」查看日文，点「译文」恢复覆盖。

| 图片翻译方式 | 适合什么情况 | 还需要设置什么 | 翻译 API 收到什么 |
| --- | --- | --- | --- |
| 视觉模型（默认） | 希望模型参考画面和上下文 | 填写支持图像输入的「图片模型」 | 压缩后的整图或框选区域 |
| 手机本地 OCR + 文本翻译（实验） | Android 用户希望图片留在本机，或只有文本模型 | 点「下载／校验模型」，首次联网下载约 30 MB，图片模型可留空 | 识别出的文字，不含图片或图片网址 |

两种方式都会发送目标语言和相关提示词，包括你设置的作品背景、术语表。**本地识字可以离线，翻译仍需调用 API**。OCR 失败时应用不会自动上传图片。详见[翻译模块的隐私说明](PRIVACY.bilingual.md)。

## 阅读时怎么用

| 想做什么 | 操作 |
| --- | --- |
| 翻译当前图片 | 点「整图」。如果对白密集，改用「框选」分几次翻译。 |
| 移开挡住画面的译文 | 点「调整」，拖动译文框或缩放手柄。点「重置框位」可撤销位置调整。 |
| 统一角色译名 | 在设置的术语表里每行写一组 `原文 = 固定译名`。 |
| 翻译标题或评论 | 点「翻译文本」，或选中文字后长按、右键选择「翻译选中文本」。 |
| 删除当前图片的结果 | 点「清空译文」。只想看原画时用「原图」，切回来无需再次请求。 |

> [!IMPORTANT]
> **「整页翻译」会依次处理当前作品的全部图片，包括尚未浏览的图片。** 这会增加下载流量和 API 费用。可以中途停止，已完成的结果会留在本次阅读会话中。退出阅读器后，译文和手动调整的框位会清空。

## 日漫竖排识别效果

Android 当前使用 **PP-OCRv6 small**。我们从同一部日漫中选取 6 页，手工标注了 43 个竖排对白区、569 个字符，在同一台 Android 真机上测试。下面是相同图片输入下的本地识别表现，不含翻译耗时。

| 引擎 | 输入长边 | 平均耗时 / 页 | 竖排字错率 | 命中对白区 | 单框定位达标 |
| --- | ---: | ---: | ---: | ---: | ---: |
| PP-OCRv6 small | 1152 px | 1.10 秒 | 0.35% | 43/43 | 8/43 |
| PaddleOCR-VL-1.8 | 1152 px | 68.98 秒 | 32.16% | 31/43 | 22/43 |
| PP-OCRv6 small | 756 px | 1.02 秒 | 1.23% | 43/43 | 11/43 |
| PaddleOCR-VL-1.8 | 756 px | 18.05 秒 | 2.99% | 43/43 | 36/43 |

字错率按人工标注归组、从右到左拼列后计算。**认对文字仍可能把一个气泡拆成多块**，跨分镜的阅读顺序也可能出错。VL 仅用于对照，1152 px 时有 3 页重复生成并触及输出上限。小样本结果只反映本次设备、模型和参数。

[查看逐页耗时、阅读顺序、定位标准和分组实验](docs/ocr-manga-comparison.zh-CN.md) · [模型来源与校验值](LICENSES/local-ocr/README.md)

## 更多说明

- [详细使用指南](https://github.com/cyreneEGO093/JHenTai-Babel/blob/main/README.bilingual.md)涵盖工具栏、提示词、批量任务、请求限制和重试。
- [构建与测试](BUILDING.md)列出固定版本的 Flutter、Android 和 Windows 工具链。应用不会自动更新，可从「关于 → 手动下载本衍生版」进入发行页。
- 本项目基于 [JHenTai](https://github.com/jiangtian616/JHenTai) 和 [Bilingual Lite](https://github.com/cyreneEGO093/bilingual-lite)，组合衍生版按 [GPL-3.0-only](LICENSE) 分发。上游 JHenTai 保留 Apache-2.0 许可。详见 [NOTICE](NOTICE) 与[第三方许可记录](LICENSES/REVIEW.md)。

这是个人自用的实验项目。衍生版的开发与改动完全由 GPT-6 Astra 通过 vibe coding 完成，不保证可靠性、翻译准确性或后续维护。上游及第三方代码保留原作者署名。本项目与上游维护者、OpenRouter 和模型供应商均无隶属关系。请将衍生版问题反馈到[本仓库](https://github.com/cyreneEGO093/JHenTai-Babel/issues)。
