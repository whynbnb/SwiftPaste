<p align="center">
  <img src="Support/Assets.xcassets/AppIcon.appiconset/appicon-mac-256@2x.png" width="128" alt="SwiftPaste 图标">
</p>

# SwiftPaste

[English](README.md) · **简体中文**

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15%2B-blue?logo=apple&logoColor=white" alt="macOS 15+">
  <img src="https://img.shields.io/badge/Swift-6.0-orange?logo=swift&logoColor=white" alt="Swift 6.0">
  <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-lightgrey?logo=apple&logoColor=white" alt="Apple 芯片">
  <img src="https://img.shields.io/badge/license-MIT-green" alt="MIT">
</p>

> **提示**：本项目由 Vibe Coding 而成（DeepSeek V4.1 Flash 1214 / OpenCode / HITL）。

低内存的 macOS 菜单栏剪切板历史。复制文字、图片、文件即被记录；大体积内容一律落盘，内存中只保留轻量元数据。基于 Swift 6 + SwiftUI，仅 Apple 芯片，macOS 15+。

<p align="center">
  <img src="docs/preview-cn.png" width="720" alt="SwiftPaste 面板与悬浮预览">
</p>

## 核心特性

- **剪切板历史**：记录文字、图片、文件，内存中只保留元数据；来源提供 HTML/RTF 时会在纯文本旁保留富文本格式
- **菜单栏 App**：全局快捷键可自定义录制（默认 `⌘⇧C`），支持键盘导航、收藏、实时当前剪切板及右键最近条目
- **面板操作**：点击复制、多选批量收藏/删除/导出、复制前编辑文本、单条过期时间、自定义面板尺寸，以及大列表懒加载与按天/按月分组
- **预览与操作**：系统 Quick Look（`Space`）、悬浮预览、颜色色块、不可见字符提示、三种行样式、文本转换、JSON/Base64/URL 工具与本地 Vision 图片 OCR
- **搜索**：输入即全文搜索，支持类型/日期/来源筛选、最近搜索、引号短语、排除词、字段语法（`type:`、`app:`、`after:`、`before:`、`is:favorite`）、正则，并在结果区显示匹配的固定片段
- **固定片段**：保存常用回复、地址或模板，支持分组、标签、搜索、排序、独立全局快捷键，以及 `{date}` / `{time}` / `{datetime}` / `{clipboard}` / `{year}` / `{month}` / `{day}` / `{weekday}` / `{timestamp}` 占位符
- **隐私控制**：可选忽略临时/隐藏内容、不记录指定 App、本地敏感内容识别、忽略内容正则、定时暂停记录、剪切板自动清空，以及睡眠/锁屏/退出时清空；默认全部关闭或为空
- **清理与存储**：可选的按月/按年滚动清理、存储总量上限、按类型清理历史、手动清理、破坏性操作前安全备份、孤立文件清理，以及 SQLite 压缩（FTS5 optimize + VACUUM + WAL 截断）
- **备份恢复**：按时间范围导出/导入 zip，支持合并或覆盖模式、可选 AES-256-GCM 密码加密、可配置间隔与保留份数的自动备份，以及 JSON 设置导出/导入
- **自动化与语言**：Shortcuts App Intents、菜单栏最近条目、命令行（`--list`、`--search`、`--copy-latest`），以及 English / 简体中文 / 繁體中文 / 日本語 界面

## 快速开始

点击菜单栏图标或按 `⌘⇧C` 打开面板。点击条目即复制并关闭面板；悬停查看详情，按 `Space` 打开 Quick Look，点击星标加入收藏。右键菜单栏图标可查看最近条目、控制记录、打开设置/关于、重启或退出。

## 系统要求与安装

- macOS 15 或更高
- Apple 芯片（arm64）
- 构建需要 Xcode 16+ / Swift 6

下载 `SwiftPaste-x.y.dmg`，打开后将 **SwiftPaste** 拖入 **Applications**。发布版本使用临时（ad-hoc）签名；若首次打开被系统拦截，右键选择「打开」，或执行：

```bash
xattr -dr com.apple.quarantine /Applications/SwiftPaste.app
```

## 构建

用 Xcode 打开 `SwiftPaste.xcodeproj` 并运行 **SwiftPaste** scheme，或在命令行构建：

```bash
swift run -c release
```

工程由 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 从 `project.yml` 生成；新增或移动源码文件后执行 `xcodegen generate`。

## 文档

- [完整指南](docs/guide.zh-CN.md)：完整功能说明、快捷键、命令行、数据位置、内存设计与构建细节
- [Full guide](docs/guide.md)：English documentation

## 开源协议

[MIT](LICENSE) © 2026 0x574859
