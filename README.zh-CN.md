# SwiftPaste

[English](README.md) · **简体中文**

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15%2B-blue?logo=apple&logoColor=white" alt="macOS 15+">
  <img src="https://img.shields.io/badge/Swift-6.0-orange?logo=swift&logoColor=white" alt="Swift 6.0">
  <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-lightgrey?logo=apple&logoColor=white" alt="Apple 芯片">
  <img src="https://img.shields.io/badge/license-MIT-green" alt="MIT">
</p>

> **提示**：本项目使用 Vibe Coding 构建（DeepSeek V4.1 Flash / OpenCode）。

低内存的 macOS 菜单栏剪切板历史。复制文字、图片、文件即被记录；大体积内容一律落盘，内存中只保留轻量元数据。基于 Swift 6 + SwiftUI，仅 Apple 芯片，macOS 15+。

<p align="center">
  <img src="Support/Assets.xcassets/AppIcon.appiconset/appicon-mac-256@2x.png" width="128" alt="SwiftPaste 图标">
</p>

<p align="center">
  <img src="docs/preview-cn.png" width="720" alt="SwiftPaste 面板与悬浮预览">
</p>

## 特性

- **剪切板历史**：文字、图片、文件
- **内存优先**：列表只保留元数据；全文与图片落盘，按需读取
- **菜单栏 App**（`LSUIElement`），无 Dock 图标
- **全局快捷键** 呼出面板，可自定义录制，默认 `⌘⇧C`（可关闭）
- **键盘导航**：`↑`/`↓` 选择、`Enter` 粘贴、`Space` 用系统快速查看预览选中条目、`⌘1`–`⌘9` 快速粘贴前九条
- **暂停/继续记录**：可暂停 5/15/60 分钟后自动恢复；暂停时菜单栏图标显示一条斜杠
- **点击即复制**：点击条目复制到系统剪切板并关闭面板，随后按 ⌘V 粘贴
- **快捷操作**：打开文件/链接、在 Finder 中显示、复制文件路径或文件名、用预览打开图片，以及导出文本/图片
- **文本转换**：去除 HTML/Markdown、裁剪/合并行、大小写、JSON 美化/压缩、Base64/URL 编解码、行排序/去重
- **固定片段**：在独立页面保存常用回复、地址或模板，点击即可复制使用
- **备份恢复**：将历史记录和收藏导出为 zip，在另一台 Mac 上合并导入
- **当前剪切板**：面板顶部实时显示当前剪切板内容，已在历史中会标注
- **收藏**：星标条目，单独 Tab 浏览
- **悬浮预览**：悬停片刻后显示详情浮层，面板顶部有一键开关
- **显示模式**：详细 / 单行 / 紧凑
- **面板高度**：少 / 普通 / 多
- **颜色预览**：hex / `rgb()` / `hsl()` 等文本显示色块
- **不可见字符**：零宽等无字形字符在预览中以 `◌` 占位符显示，避免看起来是空白
- **图片 OCR**：右键图片「提取文字」，本地识别后作为新的文本条目置顶并复制
- **搜索历史**：输入即过滤；短预览即时匹配，长文本会在后台检索正文；搜索框右侧的漏斗菜单可按文字 / 图片 / 文件筛选（可在设置中关闭）
- **浏览器搜索**：在预览或右键菜单中搜索文本，引擎可配置（Google、Bing、DuckDuckGo、百度、Yandex，或带 `%@` 的自定义 URL 模板）
- **隐私过滤**（可选）：可忽略被标记为临时/隐藏的剪贴板内容，可设置不记录指定 App，也可在复制后自动清空系统剪贴板（历史保留）
- **来源 App**：每条内容显示复制来源应用的小图标（可关闭）
- **拖拽导出**：把条目拖到其它 App；图片/文件导出对应文件，文本导出为字符串，多文件条目导出为一个文件夹（尽量用硬链接）
- **快捷操作**：右键或悬浮预览可打开链接、打开文件、在 Finder 中显示、把文本导出为 `.txt`、把图片导出；重复复制同一内容会重新置顶
- **清空当前剪切板**：不影响历史
- **清理失效条目**：一键移除存储内容或原文件已丢失的条目
- **转换文本**：右键文本条目可去除 HTML 标签、去除 Markdown 标记、去首尾空白、合并为单行、折叠空白、去除空行、大小写转换；结果作为最新条目并复制
- **菜单栏图标可选**：8 个预设图标
- **开机自启**（仅打包构建）
- **外观**：跟随系统 / 浅色 / 深色，跟随系统 / 简体中文 / English
- **历史条数上限**：20 / 50 / 100 / 150 / 200
- **可选诊断日志**：默认关闭；可在设置中复制、打开或清除日志
- **关于**：可从面板左上角、右键菜单、设置三处进入

## 系统要求

- macOS 15 或更高
- Apple 芯片（arm64）
- Xcode 16+ / Swift 6（用于构建）

## 安装

下载 `SwiftPaste-x.y.dmg`，打开后将 **SwiftPaste** 拖入 **Applications**。

发布版本使用临时（ad-hoc）签名，首次打开系统可能拦截：右键选择「打开」，或执行：

```bash
xattr -dr com.apple.quarantine /Applications/SwiftPaste.app
```

## 构建

### Xcode（推荐）

打开 `SwiftPaste.xcodeproj`，选择 **SwiftPaste** scheme 运行。产物是标准的 `SwiftPaste.app`（`LSUIElement`，无 Dock 图标）。

工程由 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 从 `project.yml` 生成；新增或移动源码文件后重新生成：

```bash
xcodegen generate
```

### Swift Package Manager

```bash
swift run -c release
```

SPM 构建的是无 app bundle 的裸可执行文件，因此部分「仅打包构建」的功能不可用（App 图标、开机自启）。查看产物路径：

```bash
swift build -c release --show-bin-path
```

`Sources/` 与 `Package.swift` 是单一事实来源，两种方式编译同一份代码。

## 使用

- 点击菜单栏图标打开面板，或按 `⌘⇧C`
- 点击条目即复制并关闭面板，随后按 ⌘V 粘贴
- 悬停条目查看详情预览
- 选中条目后按 `Space` 用系统快速查看预览，再按 `Space` 或 `Esc` 关闭
- 点击星标加入收藏
- 右键菜单栏图标打开快捷菜单：
  - 记录剪切板（开启时打勾）
  - 开机自启（开启时打勾；SPM 构建下禁用）
  - 清空历史
  - 设置
  - 关于
  - 重启
  - 退出

## 数据位置

```
~/Library/Application Support/SwiftPaste/
```

- `index.json`：历史元数据
- `favorites.json`：收藏元数据
- `snippets.json`：固定片段
- `payloads/`：文字与图片实体
- `favorites/`：收藏内容的独立副本
- `DragExport/`：拖出多文件条目时的临时文件夹（启动时清理）
- `Logs/SwiftPaste.log`：诊断日志（仅在启用日志时写入）

设置中的备份会将历史、收藏及其文件打包为 zip；不包含固定片段和偏好设置。

## 内存策略

| 类型 | 内存中 | 磁盘 |
|------|--------|------|
| 文字 | 预览（≤80 字）+ 长度 | 全文 `.txt` |
| 图片 | 标签 + 可选 64px 缩略图（行消失即释放） | 原图 |
| 文件 | 路径字符串 | 无（引用原路径） |

历史默认最多 50 条，超出自动删除最旧条目并清理其磁盘文件。

## 开源协议

[MIT](LICENSE) © 2026 0x574859
