<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="FoliaApp/Resources/Assets.xcassets/FoliaBrandIcon.imageset/brand_dark_2x.png">
    <img src="FoliaApp/Resources/Assets.xcassets/FoliaBrandIcon.imageset/brand_2x.png" width="92" height="92" alt="Folia">
  </picture>

  <h1>Folia</h1>

  <p><strong>macOS 原生文献、电子书与笔记工作台</strong></p>

  <p>
    <a href="https://github.com/Yuyang-Chen-1121/Folia/releases"><img src="https://img.shields.io/badge/Release-v1.0.2-1f6feb?style=flat-square" alt="v1.0.2"></a>
    <img src="https://img.shields.io/badge/macOS-14.0%2B-000000?style=flat-square&logo=apple&logoColor=white" alt="macOS 14.0+">
    <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-555555?style=flat-square" alt="Universal">
    <img src="https://img.shields.io/badge/Swift%206-Zero%20Deps-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6">
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache--2.0-2ea44f?style=flat-square" alt="Apache-2.0"></a>
  </p>

  <p>
    <strong><a href="#下载与安装">下载安装</a></strong> ·
    <a href="#核心功能">核心功能</a> ·
    <a href="#性能与体积">性能与体积</a> ·
    <a href="#快捷键与源码构建">快捷键与源码</a>
  </p>
</div>

<p align="center">
  <img src="assets/readme/workspace.webp" width="1120" alt="Folia 工作台：液态玻璃悬浮面板、烟雨江南水墨皮肤、PDF 批注阅读与右侧元数据检查器">
</p>

---

## 核心功能

### 论文阅读与可溯源笔记

- **PDF 阅读与双向批注**：单/双页版式、大纲导航，支持 5 色高亮、下划线与区域摘录，删除批注自动同步清除高亮。
- **Markdown 双向笔记**：编辑、双栏同步对照与预览三模式；按 <kbd>⇧</kbd><kbd>⌘</kbd><kbd>N</kbd> 新建关联笔记或键入 `@` 插入可编辑引文，点击即在侧边分屏跳回 PDF 精确页码，右侧自动汇总双向反链。
- **元数据与引用**：自动补全 DOI / arXiv / 期刊信息并按模板重命名物理文件，一键复制 **BibTeX · APA · IEEE · GB/T 7714**。

<p align="center">
  <img src="assets/readme/linked-notes.webp" width="1120" loading="lazy" alt="Folia 分屏对照：左侧 Markdown 笔记与可编辑出处链接，右侧对应 PDF 原文第 2 页高亮">
</p>

### 电子书架与沉浸阅读

- **智能封面书架**：自动汇聚电子书并提取封面与简介，按智能分类、分组或作者整齐陈列。
- **多格式开箱即读**：原生支持无 DRM 的 **EPUB / MOBI / PRC / AZW**（内置纯 Swift 静默转码），提供仿真物理翻页与连续滚动双模式，自适应浅色与深色夜读体验。

<p align="center">
  <img src="assets/readme/bookshelf.webp" width="1120" loading="lazy" alt="Folia 智能书架：按哲学、文学、科学自动分类并展示经典藏书封面">
</p>

<p align="center">
  <img src="assets/readme/epub-reader.webp" width="1120" loading="lazy" alt="Folia 深色水墨模式下的 EPUB 双页沉浸阅读与中缝书脊质感">
</p>

### 极速检索、明文库与原生打磨

- **毫秒全文检索（<kbd>⇧</kbd><kbd>⌘</kbd><kbd>F</kbd>）**：基于 SQLite FTS5 与中文分词，跨 PDF、电子书、批注与笔记毫秒定位页码/章节/行号；配合 <kbd>⌘</kbd><kbd>K</kbd> 命令面板纯键盘操控。
- **明文分组存储**：按分组文件夹明文存放原始文件（无哈希乱码，Finder 直接读写），支持文件夹导入、多选拖拽、单文件多分组标签与废纸篓「放回原位置」。
- **零配置云盘备份**：自动识别本机 iCloud Drive / Google Drive / OneDrive / Dropbox 等目录，基于 SHA-256 与 `VACUUM INTO` 执行增量多版本快照。
- **视觉定制与双语**：内置 13 色光谱、可开关专属艺术主题皮肤、简体中文 / English 实时切换，以及 macOS 系统分享扩展（「收集到 Folia」）。

---

## 性能与体积

全部功能打包进单一通用原生应用，零 Electron 与外部运行时开销。

| 指标              | 实测数据                                           |
| ----------------- | -------------------------------------------------- |
| **Universal DMG** | **9.1 MiB**（ZIP 8.7 MiB / 解包 13.3 MiB）         |
| **常驻物理内存**  | **66.4 MiB**（M3 16 GB，400 本书库启动中位数）     |
| **万篇全文检索**  | **2.69 ms** 中文 / **0.47 ms** 英文（10,000 文档） |
| **支持格式**      | PDF · EPUB · MOBI / AZW · Markdown · TXT           |

---

## 下载与安装

前往 **[GitHub Releases](https://github.com/Yuyang-Chen-1121/Folia/releases)** 下载 **macOS 14.0+** 通用安装包（支持 Apple Silicon 与 Intel）：

- **DMG（推荐）**：打开 `Folia-1.0.2-macOS-universal.dmg`，将 **Folia.app** 拖入「应用程序」。
- **ZIP**：解压 `Folia-1.0.2-macOS-universal.zip`，将 **Folia.app** 移至「应用程序」。

> [!NOTE]
> v1.0.2 使用本地临时签名，未经 Apple 公证。首次打开若遇系统拦截，前往「**系统设置 → 隐私与安全性**」点击「**仍要打开**」即可（[Apple 指南](https://support.apple.com/zh-cn/102445)）。

---

## 快捷键与源码构建

<details>
<summary>⌨️ 常用快捷键</summary>
<br>

| 快捷键                                                          | 功能                | 快捷键                                              | 功能         |
| --------------------------------------------------------------- | ------------------- | --------------------------------------------------- | ------------ |
| <kbd>⌘</kbd><kbd>O</kbd> / <kbd>⇧</kbd><kbd>⌘</kbd><kbd>O</kbd> | 导入文件 / 文件夹   | <kbd>⇧</kbd><kbd>⌘</kbd><kbd>F</kbd>                | 全局全文检索 |
| <kbd>⌘</kbd><kbd>N</kbd> / <kbd>⇧</kbd><kbd>⌘</kbd><kbd>N</kbd> | 新建笔记 / 关联笔记 | <kbd>⌘</kbd><kbd>K</kbd>                            | 命令面板     |
| <kbd>⌘</kbd><kbd>S</kbd>                                        | 保存当前文档        | <kbd>⌘</kbd><kbd>\\</kbd>                           | 切换侧边栏   |
| <kbd>⌥</kbd><kbd>⌘</kbd><kbd>S</kbd>                            | 切换分屏对照        | <kbd>⌥</kbd><kbd>⌘</kbd><kbd>I</kbd>                | 切换检查器   |
| <kbd>⇧</kbd><kbd>⌘</kbd><kbd>B</kbd>                            | 立即云端增量备份    | <kbd>⌘</kbd><kbd>,</kbd> / <kbd>⌘</kbd><kbd>?</kbd> | 设置 / 帮助  |

</details>

<details>
<summary>🛠️ 从源码构建与运行测试</summary>
<br>

需要 macOS 14.0+ 与 Xcode 16+（Swift 6），零第三方依赖。可直接打开 `Folia.xcodeproj` 按 <kbd>⌘</kbd><kbd>R</kbd> 运行，或使用命令行：

```bash
bash Scripts/test.sh            # 运行全部单元测试与 FTS5 性能基准
bash Scripts/build.sh Release   # 编译 Universal Release 应用
bash Scripts/package_release.sh # 打包 DMG / ZIP 与 SHA256SUMS.txt
```

核心逻辑拆分为 `Packages/FoliaKit` 下的 6 个零依赖 SwiftPM 模块：`FoliaCore`、`FoliaStorage`、`FoliaMetadata`、`FoliaReader`、`FoliaLibrary`、`FoliaSync`。

</details>

---

<div align="center">
  <a href="https://github.com/Yuyang-Chen-1121/Folia/releases">Releases</a> ·
  <a href="https://github.com/Yuyang-Chen-1121/Folia/issues">Issues</a> ·
  <a href="LICENSE">Apache-2.0 License</a>
</div>
