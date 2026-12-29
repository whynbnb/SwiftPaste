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
  <img src="Support/Assets.xcassets/AppIcon.appiconset/appicon-mac-256@2x.png" width="128" alt="SwiftPaste 图标">
</p>

<p align="center">
  <img src="docs/preview-cn.png" width="720" alt="SwiftPaste 面板与悬浮预览">
</p>

## 核心特性

- **剪切板历史**：记录文字、图片、文件，内存中只保留元数据
- **菜单栏 App**：全局快捷键可自定义录制（默认 `⌘⇧C`），支持键盘导航、收藏与实时当前剪切板
- **系统快速查看**：选中条目按 `Space` 用系统 Quick Look 预览；另有悬浮预览、颜色色块、不可见字符提示与三种行显示模式
- **快捷操作与文本转换**：打开或显示文件、复制路径、清理文本、JSON/Base64/URL 转换，以及本地 Vision 图片 OCR
- **搜索**：输入即搜索，可按文字/图片/文件筛选，或在常用浏览器中搜索选中文本
- **固定片段**：保存常用回复、地址或模板，点击即可复制
- **隐私控制**：可忽略临时/隐藏内容、不记录指定 App、定时暂停记录，以及可选的剪切板自动清空
- **清理与存储**：可选的按月/按年滚动清理、存储总量上限、手动清理、孤立文件清理，以及 SQLite 压缩（FTS5 optimize + VACUUM + WAL 截断）
- **备份恢复**：将历史、收藏和固定片段按时间范围导出为 zip，可选每日自动备份，并在另一台 Mac 上合并导入；偏好设置可导出/导入为 JSON

## 快速开始

点击菜单栏图标或按 `⌘⇧C` 打开面板。点击条目即复制并关闭面板；悬停查看详情，按 `Space` 打开 Quick Look，点击星标加入收藏。右键菜单栏图标可控制记录、打开设置/关于、重启或退出。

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

- [完整指南](docs/guide.zh-CN.md)：完整功能说明、快捷键、数据位置、内存设计与构建细节
- [Full guide](docs/guide.md)：English documentation

## 开源协议

[MIT](LICENSE) © 2026 0x574859
