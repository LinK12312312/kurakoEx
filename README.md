# kurakoEx (`v0.0.1`)

> **声明**：本项目是基于 [Tesget512/Kurako](https://github.com/Tesget512/Kurako)（GPL-3.0）与 [marlboro-advance/mpvex](https://github.com/marlboro-advance/mpvex)（Apache-2.0）整合打造的**非官方开源衍生版**，遵循 **GPL-3.0** 协议开源。

**kurakoEx** 保留 Kurako 的番剧库管理、Bangumi 进度追踪与元数据刮削能力，同时将播放器内核、界面与滤镜体系完整替换为 **mpvex**，并围绕本地/WebDAV 追番与外挂字幕体验做了大量增强。

---

## 主要特性

### 1. 内置 mpvex 播放内核与界面
- 播放界面、解码设置、**Anime4K 着色器滤镜**、**精细化倍速预设**与控制栏定制全部采用 `mpvex` 原生体验。
- 播放进度、倍速与续播断点与 Kurako 数据库双向同步，支持自动连播下一集。

### 2. 智能外挂字幕匹配与播放选轨
- **可开关的同目录匹配规则**（不扫子目录）：支持「完全同名」「同名前缀+语言后缀」「番名与集数智能匹配」「仅匹配末尾集数（防 `86` / `100` 等片名数字干扰，支持 `[01][1080p]` / `.FLAC]` 等格式）」「单视频目录兜底」「简繁优先级排序」。
- **默认自动显示与原名保留**：单字幕直接自动开启显示；多字幕按 **简体中文 > 繁体中文 > 其他语言** 自动选中，并在字幕轨列表中保留原始文件名。
- **远程同目录直选 + 本机字幕直选**：播放界面点击添加外挂字幕时，远程剧集可直接弹出 `当前目录字幕` 列表；本机文件选择器支持授予 `MANAGE_EXTERNAL_STORAGE` 权限，直接浏览 `.ass` / `.srt`。

### 3. 射手网（伪）/ Assrt 在线字幕一条龙
- 在 `偏好设置 → 字幕` 安全配置 Assrt API Token（加密存储 + 一键测试可用配额）。
- 番剧详情页右上角一键搜索（自动用**中文名 + 日文原名**合并查询、简体合集置顶），支持下载前**在线预览 `filelist` 文件清单**。
- 下载解压后支持**多目录/简繁过滤、剧集 ↔ 字幕自动配对、点击手选、长按拖拽互换集数、按顺序对应**；上传前按视频同名并保留 `.sc`/`.tc` 后缀重命名，串行覆盖上传至 WebDAV 同目录（内置防 CloudDrive2 临时文件残留策略，也支持改存 App 本地目录）。

### 4. ASS 字幕字体导入管理
- 在 `偏好设置 → 字幕 → 字幕字体管理` 支持直接导入 `.ttf` / `.otf` / `.ttc` 单字体或 `.zip` / `.rar`（含 RAR5）/ `.7z` 字体压缩包（支持中文 GBK 文件名压缩包，自动复制至 `mpvex` 的 `sub-fonts-dir` 实时生效），支持查看空间占用、搜索、单删与清空。

### 5. WebDAV 精细化扫描控制与稳定性修复
- 在 `偏好设置 → 媒体来源` 支持跳过 `.` 开头隐藏目录、跳过 NAS/系统回收站目录、按最小视频体积过滤（绝不影响外挂字幕加载）、自定义视频格式、关键词排除与最大扫描深度。
- 修复了 Rust `anitomy-rs` 在非 ASCII 中文 WebDAV 路径下的 UTF-8 切片崩溃问题；移除启动更新检查弹窗。

---

## 下载安装

请前往右侧 **[Releases](https://github.com/LinK12312312/kurakoEx/releases)** 下载安装包（`kurakoEx-v0.0.1-arm64-v8a.apk`）：
- 当前测试构建包名为 `com.tesget.kurako.dev`（显示名称 `Kurako Dev`），**可与原版 Kurako 共存安装，互不覆盖数据**。
- 系统要求：Android 8.0+（`arm64-v8a`）。

---

## 目录结构

- `Kurako/` — Flutter 主应用与 Rust 核心库（含 `rust/third_party/anitomy-rs`、Android 宿主与归档桥接）
- `mpvex/` — 集成进播放器的 `mpvex` Android Library 模块
- `THIRD_PARTY_NOTICES.md` — 第三方开源许可与修改说明
- `LICENSE` — GPL-3.0 全文

---

## 开源协议

本项目整体依据 [GNU General Public License v3.0 (GPL-3.0)](LICENSE) 开源分发。上游版权声明及各自组件许可请参见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
