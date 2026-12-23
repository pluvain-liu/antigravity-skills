# Antigravity Skills (`claude-migrated`)

个人整理并用于 Antigravity（反重力）的自定义 / 迁移插件，包含常用开发流程 **Skills**、本地图片 **OCR** 工具以及配套 **Subagents**。

> 所有涉及本机用户目录的路径均已脱敏为可移植写法（如 `$env:USERPROFILE`）。

## 目录结构

```text
.
├── plugin.json                # Antigravity 插件清单
├── skills/
│   ├── code-review/           # PR 代码审查流程
│   ├── feature-dev/           # 引导式功能开发流程（先理解、再澄清、后设计与实现）
│   ├── frontend-design/       # 前端视觉与交互设计规范（Apache-2.0）
│   ├── ocr/                   # 图片文字识别（Windows.Media.Ocr + 可选 Tesseract）
│   └── skill-creator/         # Skill 创建、验证与评测工具集（Apache-2.0）
└── agents/
    ├── code-architect.md      # 架构设计子代理
    ├── code-explorer.md       # 代码库分析子代理
    ├── code-reviewer.md       # 代码审查子代理
    └── code-simplifier.md     # 代码精简子代理
```

### 内容一览

| 名称 | 类型 | 平台兼容性 | 额外依赖 | 协议说明 |
| --- | --- | --- | --- | --- |
| `code-review` | Skill | Windows / macOS / Linux | 无 | 迁移自 Claude Code 插件 |
| `feature-dev` | Skill | Windows / macOS / Linux | 无 | 迁移自 Claude Code 插件 |
| `frontend-design` | Skill | Windows / macOS / Linux | 无 | Apache-2.0（见 `LICENSE.txt`） |
| `ocr` | Skill | **仅 Windows 10/11** | 可选 Tesseract 或 Windows `en-US` OCR 语言包 | 自定义 PowerShell 脚本 |
| `skill-creator` | Skill | Windows / macOS / Linux | Python 3（仅运行评测/打包脚本时需要） | Apache-2.0（见 `LICENSE.txt`） |
| `agents/*` | Subagent | Windows / macOS / Linux | 无 | 迁移自 Claude Code 插件 |

---

## 安装与不同环境路径说明

将本仓库克隆（或复制）到 Antigravity 的**全局插件目录**即可自动加载：

| 操作系统 | 全局插件目录 | 克隆命令 |
| --- | --- | --- |
| **Windows** (PowerShell) | `%USERPROFILE%\.gemini\config\plugins\claude-migrated` | `git clone https://github.com/pluvain-liu/antigravity-skills.git "$env:USERPROFILE\.gemini\config\plugins\claude-migrated"` |
| **macOS** (Terminal) | `~/.gemini/config/plugins/claude-migrated` | `git clone https://github.com/pluvain-liu/antigravity-skills.git ~/.gemini/config/plugins/claude-migrated` |
| **Linux** (Shell) | `~/.gemini/config/plugins/claude-migrated` | `git clone https://github.com/pluvain-liu/antigravity-skills.git ~/.gemini/config/plugins/claude-migrated` |

> **路径提示**：
> - Antigravity 会自动发现 `~/.gemini/config/plugins/<插件名>/plugin.json`（Windows 下对应 `%USERPROFILE%\.gemini\config\plugins\<插件名>\plugin.json`）。
> - 如果你更改了插件目录名（例如直接使用 `antigravity-skills`）或只想将单个 skill 复制到项目目录 `.agents/skills/<name>/`，请同步调整 `skills/ocr/SKILL.md` 中的脚本调用路径。
> - 如果你使用的是非 Windows 系统，建议只使用 `code-review`、`feature-dev`、`frontend-design`、`skill-creator` 与 `agents/`，忽略或移除 `skills/ocr/`。

---

## 额外依赖与下载说明

### 1. `ocr` Skill（重点）

`skills/ocr/scripts/ocr.ps1` 基于 **Windows 内置 `Windows.Media.Ocr`**，无需联网即可识别简体中文（`zh-Hans-CN`），但不同语言和系统需要留意：

- **Windows 英文识别增强（推荐额外安装 Tesseract）**：
  脚本会自动检测 `PATH` 或常见安装目录下的 Tesseract，用于提升英文及中英混排准确率：
  ```powershell
  winget install --id UB-Mannheim.TesseractOCR -e --source winget --accept-source-agreements --accept-package-agreements
  ```
- **Windows 英文识别备选（官方语言包）**：
  不装 Tesseract 时，也可安装 Windows `en-US` OCR 语言包（需管理员权限 / 依赖 Windows Update）：
  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\plugins\claude-migrated\skills\ocr\scripts\install-languages.ps1" -Languages "en-US"
  ```
  或手动运行：
  ```powershell
  Add-WindowsCapability -Online -Name "Language.OCR~~~en-US~0.0.1.0"
  ```
- **macOS / Linux**：
  无法运行 `Windows.Media.Ocr` 脚本。如需本地 OCR，可自行通过包管理器安装 Tesseract 后配合终端使用：
  - macOS: `brew install tesseract tesseract-lang`
  - Ubuntu/Debian: `sudo apt install tesseract-ocr tesseract-ocr-chi-sim`
  （对于多模态模型，日常单张截图识字直接看图即可；本 skill 主要用于离线批量、严格防幻觉或需要词级坐标 JSON 的场景。）

### 2. `skill-creator` Skill

- 仅查看规范与编写 `SKILL.md` 时无需额外依赖。
- 运行 `scripts/` 与 `eval-viewer/` 下的辅助脚本需要 **Python 3**。
- `scripts/improve_description.py` 等自动化评测循环依赖 Claude Code CLI 认证环境，在纯 Antigravity 环境下可仅参考文档或使用 `quick_validate.py` / `package_skill.py` 等本地脚本。

---

## 说明

- 本仓库**不包含** Anthropic 专有协议的文档技能（`docx` / `pdf` / `pptx` / `xlsx`），也不包含 Antigravity 内置技能及其他第三方插件（如 `mobbin`、`gmail`）。
- 如需查看各组件许可证，请分别参阅对应目录中的 `LICENSE.txt`。
