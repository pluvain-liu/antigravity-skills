---
name: ocr
description: "识别图片中的文字（图片 OCR）。当用户要求读取/识别/提取图片或截图中的文字时使用本 skill——例如「帮我读一下这张图片里的字」「把截图里的文字提取出来」「识别图片中的文本」。使用 Windows 内置 OCR 引擎（Windows.Media.Ocr），无需第三方安装，支持中文、英文及中英混合内容，并还原原图的排版（换行、缩进、间距）。本工具只返回引擎真实检测到的文字：图片中没有文字时会返回 NO_TEXT_FOUND，绝不凭空编造内容。触发词：图片转文字、识别图片文字、截图文字提取、OCR、image to text。注意：PDF 内的文本提取请用 pdf skill，扫描版 PDF 需先转成图片再用本 skill。"
---

# 图片文字识别 (OCR)

## 概述

用 Windows 内置 OCR（`Windows.Media.Ocr`）识别图片里的文字。核心脚本：`scripts/ocr.ps1`。

Windows OCR 返回的每个单词都带**边界框坐标**，因此脚本能还原原图排版（换行、缩进、比例间距），而不是把文字摊平成一行。中英混合时脚本会同时跑多个引擎，按坐标逐词合并，各取所长：
- **中文**：Windows 中文 OCR 引擎（zh-Hans-CN，系统自带）
- **英文**：Tesseract 英文模型（如果已安装）或 Windows 英文 OCR 引擎（如已装语言包）
- 合并规则：中文部分取中文引擎的结果，英文部分取英文引擎的结果；Tesseract 的词会与 Windows 引擎检测到的词做空间对齐，只保留有重叠或高置信度的，防止空白图误报。

**本引擎只返回真正检测到的文字**——这是选择它的关键原因。它不会像语言模型那样在空白图片上"想象"出文字。

## 使用时机

用户给出图片路径（或图片所在目录），要求读取/识别/提取其中的文字时使用。典型场景：
- 截图（网页、聊天记录、软件界面、报错信息）
- 照片里的文字、扫描件
- 从图片中提取一段文字并进一步处理（总结、翻译、记录）

不需要用户明确说"OCR"——只要意图是"读图片里的字"，就调用本 skill。

## 调用方式

> **平台与路径说明**：本 skill 依赖 Windows 内置的 `Windows.Media.Ocr`（仅支持 **Windows 10/11**）。macOS / Linux 无法直接运行 `scripts/ocr.ps1`；如在非 Windows 环境使用，建议改用多模态模型直接看图，或自行安装 `tesseract`。以下命令默认插件安装在 `$env:USERPROFILE\.gemini\config\plugins\claude-migrated\`；若你将 skill 安装在其他目录，请把路径替换为实际目录。

```powershell
# 文本模式（默认，还原排版），最常用：
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\plugins\claude-migrated\skills\ocr\scripts\ocr.ps1" -ImagePath "C:\path\to\image.png"

# JSON 模式（每个单词的精确坐标 + 来源语言），用于需要结构化信息或进一步分析排版时：
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\plugins\claude-migrated\skills\ocr\scripts\ocr.ps1" -ImagePath "C:\path\to\image.png" -Mode json

# 列出当前已安装的 OCR 语言：
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\plugins\claude-migrated\skills\ocr\scripts\ocr.ps1" -Mode list-languages

# 指定 Windows OCR 语言（默认自动使用全部已安装语言）：
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\plugins\claude-migrated\skills\ocr\scripts\ocr.ps1" -ImagePath "C:\path\to\image.png" -Language "zh-Hans-CN,en-US"

# 输出到文件：
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\plugins\claude-migrated\skills\ocr\scripts\ocr.ps1" -ImagePath "C:\path\to\image.png" -OutFile "C:\path\to\out.txt"

# 禁用 Tesseract（仅用 Windows OCR）：
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\plugins\claude-migrated\skills\ocr\scripts\ocr.ps1" -ImagePath "C:\path\to\image.png" -NoTesseract
```

脚本会**自动检测**系统里是否安装了 Tesseract（`tesseract` 在 PATH 中，或常见安装路径），有就用它增强英文识别，没有就退回纯 Windows OCR。英文识别效果依赖 Tesseract 或 en-US 语言包是否安装。

支持格式：png / jpg / jpeg / bmp / gif / tiff。超大图片（超过引擎 10000px 限制）会自动缩放。

## 三条铁律

1. **绝不编造**。脚本输出 `NO_TEXT_FOUND` 就如实告诉用户"图片中没有检测到文字"，禁止猜测、脑补或补充内容。输出里的每个字都必须来自引擎。
2. **保留排版**。文本模式的输出已按原图换行和缩进。把它原样呈现给用户，不要自己重新合并段落或改动缩进。
3. **如实呈现，不擅改**。中英混合或低清晰度图片可能有个别字符识别错误。如实输出即可，可口头提示"该处疑似有误"，但不要擅自把 `Be刂ing` 改成 `Beijing`——那属于修正，应留给用户决定。

## 输出格式

**text 模式**：排版还原后的多行纯文本；无文字时输出单行 `NO_TEXT_FOUND`。

**json 模式**：结构大致如下，含每个单词的坐标与来源语言，适合进一步分析：
```json
{
  "source": "C:\\path\\image.png",
  "ocr_engine": "Windows.Media.Ocr",
  "languages": ["zh-Hans-CN", "en-US"],
  "image": {"width": 800, "height": 260},
  "text_detected": true,
  "lines": [
    {
      "text": "今天天气很好，我们去公园散步。",
      "x": 20, "y": 15, "width": 400, "height": 32,
      "words": [{"text": "今", "x": 20, "y": 15, "width": 22, "height": 32, "lang": "zh-Hans-CN"}]
    }
  ],
  "layout_text": "今天天气很好，我们去公园散步。"
}
```

## 语言与故障排查

- **中文**：Windows OCR 自带 `zh-Hans-CN`，开箱即用，识别效果良好。
- **英文**：推荐安装 **Tesseract**（脚本自动检测并启用）：
  ```powershell
  winget install --id UB-Mannheim.TesseractOCR -e --source winget --accept-source-agreements --accept-package-agreements
  ```
  安装后脚本会自动找到它并用于英文识别。另一种方式（Windows 官方英文 OCR 语言包，依赖 Windows Update，可能较慢或失败）：
  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\plugins\claude-migrated\skills\ocr\scripts\install-languages.ps1" -Languages "en-US"
  ```
  手动方式（管理员 PowerShell）：`Add-WindowsCapability -Online -Name "Language.OCR~~~en-US~0.0.1.0"`
- **已安装语言**：`-Mode list-languages` 列出 Windows OCR 可用语言；`tesseract --list-langs` 查看 Tesseract 语言。
- **报"No usable OCR language"**：用户指定了未安装的语言。如实告知，并建议安装对应引擎。
- **Tesseract 未安装时**：英文识别退回 Windows 中文引擎，准确率较低，属已知限制，如实说明即可。
- **识别质量**：干净、字大的图片效果好；模糊、倾斜、艺术字会降低准确率，属正常现象。
- **图片解码失败**：确认文件存在且是支持的图片格式。

## 相关限制

- 无法识别手写体（Windows OCR 面向印刷体）。
- 旋转超过约 15° 的图片建议先校正方向。
- 扫描版 PDF 请先转成 PNG/JPG 再使用本 skill（PDF 本身的文本提取见 pdf skill）。
