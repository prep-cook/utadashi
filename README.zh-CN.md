<p align="center"><img src="assets/icons/hicolor/scalable/apps/utadashi.svg" width="120" alt="utadashi 的图标"></p>

<h1 align="center">utadashi</h1>

<p align="center">KDE Plasma（Wayland）的桌面歌词：正在播放的歌唱到哪里，歌词就亮到哪里。</p>

<p align="center"><a href="README.md">English</a> · <b>简体中文</b> · <a href="README.zh-TW.md">繁體中文</a></p>

<p align="center">测试版 0.1.0-beta.5，只在 x86_64 电脑的 KDE Plasma 上试过。问题请反馈到 <a href="https://github.com/prep-cook/utadashi/issues">Issues</a>。</p>

![桌面上的歌词面板：一句较长的英文歌词边滚动边随歌声点亮，唱得快的词很快亮完，拖长音的词慢慢亮，下面是中文翻译](docs/screenshots/zh-CN/panel.webp)

歌词有逐字时间时，按歌声的快慢逐字点亮，否则逐行显示。歌词比面板宽时会滚动，有翻译时显示在下面。任何提供 MPRIS 接口的播放器都能用。

utadashi 使用 Zig 编写，窗口界面使用 [nanoui](https://github.com/justrach/nanoui)。

## 安装

需要 Wayland 上的 KDE Plasma 和 Zig 0.17.1；依赖的库见[使用指南](docs/guide/zh-CN.md#运行环境)。从 [Releases](https://github.com/prep-cook/utadashi/releases) 下载源代码，解压后在该目录执行：

```sh
zig build -Doptimize=ReleaseSafe --prefix ~/.local
~/.local/bin/utadashi
```

Gentoo 可以使用 [`packaging/gentoo`](packaging/gentoo) 里的 ebuild，已用 Portage 构建过。`packaging/arch` 有 Arch Linux 的 `PKGBUILD`，尚未实际试过。

## 快速开始

1. 启动 utadashi，再用播放器播放歌曲。
2. 拖动面板可以移动，在面板上转动鼠标滚轮可以缩放。
3. 鼠标移到面板上会出现按钮栏，点右键打开菜单。
4. 锁定后，点击会穿过面板；把鼠标移上去点小锁即可解锁。

<p align="center"><img src="docs/screenshots/zh-CN/menu.webp" width="720" alt="歌词面板、上方的按钮栏和打开的右键菜单"></p>

## 界面

### 歌词不对或时间不准

- 不是这首歌的歌词，或找不到歌词：在菜单选“选择歌词…”，改歌名或歌手再搜索，预览后挑一份，也可以指定本地歌词文件。
- 歌词差很多秒，例如视频有片头：选“从这句开始…”，歌手唱到哪一句就点哪一句，整首歌词会一起对齐。

<table>
<tr>
<td width="50%" valign="top"><img src="docs/screenshots/zh-CN/choose.webp" alt="选择歌词窗口：歌曲封面、四个搜索结果和歌词预览"></td>
<td width="50%" valign="top"><img src="docs/screenshots/zh-CN/from-line.webp" alt="面板下方打开的歌词列表：一句被高亮，下面另一句标着“当前显示”"></td>
</tr>
</table>

### 三种背景

从上到下是毛玻璃、模糊和透明。毛玻璃和模糊会让后面的画面变得柔和，透明则能看清后面的内容。

<p align="center"><img src="docs/screenshots/zh-CN/backgrounds.webp" width="720" alt="同一句歌词在三种背景上：毛玻璃有亮边，模糊透出底下的颜色，透明看得见壁纸的边缘"></p>

### 设置

字体、颜色、背景、翻译和歌词来源都在设置窗口里调整，上方的预览用你的壁纸显示效果。另有“面板”和“通用”两页，管理宽度、位置、界面语言和登录时启动。

<table>
<tr>
<td width="50%" valign="top"><img src="docs/screenshots/zh-CN/settings-appearance.webp" alt="设置的外观页：预览下方是字体、大小、文字颜色和背景"></td>
<td width="50%" valign="top"><img src="docs/screenshots/zh-CN/settings-lyrics.webp" alt="设置的歌词页：翻译、前后句、繁简转换、整体时间和四个歌词来源的顺序"></td>
</tr>
</table>

### 上一句和下一句

想提前看到下一句，可以让面板同时显示前后两句。

<p align="center"><img src="docs/screenshots/zh-CN/context.webp" width="720" alt="面板中间是唱到一半的中文歌词，上下是前一句和下一句"></p>

## 歌词来源

歌词来自网易云音乐、酷狗音乐、QQ音乐、LRCLIB 和 [AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db)。这些接口不是官方提供给 utadashi 使用的，随时可能失效。搜索时发送歌名和歌手，完整内容见[使用指南](docs/guide/zh-CN.md#发送的数据)。

## 尚未支持

GNOME、macOS、日语界面、视频字幕和音频文件内嵌的歌词。

## 更多

[使用指南](docs/guide/zh-CN.md)：命令行、文件位置、本地歌词、故障排除、构建和测试。

## 许可证

[AGPL-3.0-or-later](LICENSE)。第三方组件各自的许可证见[使用指南](docs/guide/zh-CN.md#许可证)。感谢 nanoui、AMLL TTML DB 和 Lucide。
