# SwiftPaste

低内存 macOS 菜单栏剪切板历史（Swift 6 / SwiftUI / SPM，Apple 芯片，macOS 15+）。

## 特性

- 记录文字、图片、文件
- **内存优先**：列表只保留元数据；大段文字与图片一律落盘，不常驻内存
- 菜单栏图标点击唤出
- 全局快捷键 `⌘⇧C`（可在面板底部关闭）
- 可临时暂停记录
- 点击条目写回系统剪切板并关闭面板

## 运行

### Swift Package Manager

```bash
cd SwiftPaste
swift build -c release
.build/release/SwiftPaste
```

### Xcode

直接打开 `SwiftPaste.xcodeproj`，选择 `SwiftPaste` scheme 运行即可，产物是标准的 `SwiftPaste.app`（`LSUIElement`，无 Dock 图标）。

工程由 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 从 `project.yml` 生成；修改源码目录后如需重建：

```bash
xcodegen generate
```

`Sources/` 与 `Package.swift` 保持单一事实来源，两种方式编译同一份代码，互不影响。

首次运行若被系统拦截，请到「系统设置 → 隐私与安全性」允许。

全局快捷键可能需要「辅助功能」权限（系统提示时授权即可）。

## 数据位置

`~/Library/Application Support/SwiftPaste/`

- `index.json`：仅元数据
- `payloads/`：文字与图片实体

## 内存策略

| 类型 | 内存中 | 磁盘 |
|------|--------|------|
| 文字 | 预览 ≤80 字 + 长度 | 全文 `.txt` |
| 图片 | 预览标签 + 可选 48px 缩略图（行消失即释放） | 原图 |
| 文件 | 路径字符串 | 无（引用原路径） |

历史默认最多 50 条，超出自动删最旧并清理磁盘文件。
