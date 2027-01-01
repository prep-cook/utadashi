# utadashi 使用指南

[返回 README](../../README.zh-CN.md)

## 运行环境

- 面板需要 layer-shell 协议。KWin 以外的合成器没有测试过。
- 系统托盘，用来显示托盘图标。
- 运行：D-Bus、Expat、OpenCC、libcurl、SQLite、Pango 和 cairo、FreeType、Fontconfig、Wayland 客户端库；设置和选择歌词窗口另需 GTK 4。
- 构建：上述库（GTK 除外）的开发文件、`pkg-config`、`wayland-scanner`，以及 1.45 以上的 `wayland-protocols`。

把 `~/.local/bin` 加入 `PATH`，才能直接输入 `utadashi`，或从应用启动器打开。

## 操作

- 第一次启动时，面板出现在屏幕上方并显示“等待播放”。
- 按钮栏依次是选择歌词、锁定、缩小、放大、提前、延后、设置、更多和退出。
- 在托盘图标上点右键也能打开菜单；单击图标可以隐藏或显示面板。
- 解锁还可以用托盘菜单的“解除锁定”或 `utadashi unlock`。
- 要在登录时启动，打开“设置…”>“通用”>“登录时自动启动”。
- “模糊强度”是 KWin 的设置，调整后整个桌面的模糊都会改变。

## 歌词

- 两句之间空 5 秒以上时，面板倒数到下一句。
- 中文歌词和翻译可以做繁简转换。
- utadashi 记住每首歌选过的歌词和时间调整。
- 如果每首歌都偏早或偏晚（例如使用蓝牙耳机时），在“设置…”>“歌词”中调整“整体时间”。
- 在选择歌词窗口可以“标记为无歌词”。菜单的“更换歌词”丢弃当前歌词，再找一次。
- 网易云音乐或 QQ音乐的歌曲，如果 AMLL TTML DB 有人工制作的逐字歌词，就改用它。
- 可以在“设置…”>“歌词”中逐个关闭来源或调整顺序。

### 本地歌词文件

支持 `.ttml` 和 `.lrc`。和音频文件同名的歌词文件（例如 `song.flac` 旁的 `song.ttml` 或 `song.lrc`）优先于在线结果；你为这首歌另外选过歌词时除外。

## 命令行

| 命令 | 作用 |
| --- | --- |
| `utadashi` | 启动；已在运行时显示面板 |
| `utadashi lock` | 锁定面板，点击会穿过面板 |
| `utadashi unlock` | 解除锁定 |
| `utadashi show` | 显示面板 |
| `utadashi hide` | 隐藏面板 |
| `utadashi next-output` | 将面板移至下一个屏幕 |
| `utadashi reset-position` | 将面板放回默认位置 |
| `utadashi probe` | 持续列出播放器报告的内容，按 Ctrl+C 结束 |
| `utadashi --version` | 显示版本 |
| `utadashi --help` | 显示帮助 |

## 配置和数据的位置

| 路径 | 内容 |
| --- | --- |
| `~/.config/utadashi/config.json` | 设置 |
| `~/.local/share/utadashi/utadashi.db` | 面板位置、锁定状态、每首歌的选择和时间调整，以及最多 64 MiB 的歌词缓存 |
| `~/.config/autostart/io.github.prep_cook.utadashi.desktop` | 打开“登录时自动启动”时存在 |
| `$XDG_RUNTIME_DIR/utadashi-cover/` | 选择歌词窗口需要存成文件的封面 |

支持 `XDG_CONFIG_HOME` 和 `XDG_DATA_HOME`。

## 发送的数据

| 来源 | 发送的数据 |
| --- | --- |
| 网易云音乐、QQ音乐、LRCLIB | 搜索时发送歌名和歌手；取歌词时发送搜索结果的编号 |
| 酷狗音乐 | 搜索时发送歌名、歌手和时长；取歌词时发送结果的编号和访问密钥 |
| AMLL TTML DB（GitHub；连不上时改用 jsDelivr） | 只发送歌曲在网易云音乐或 QQ音乐的编号 |

在选择歌词窗口输入的内容也按上表搜索。这个窗口打开时，utadashi 还会从播放器提供的网址加载歌曲封面。除此之外，不发送任何关于你或你音乐的数据。和所有网络连接一样，服务端能看到你的 IP 地址。

## 故障排除

- 面板不见了：执行 `utadashi show`，再执行 `utadashi reset-position`。
- 点不到面板：执行 `utadashi unlock`。
- 播放时仍显示“等待播放”：执行 `utadashi probe`。如果没有列出这首歌，说明播放器没有通过 MPRIS 报告。
- 歌词不对或没有歌词：用“选择歌词…”。
- 歌词稍快或稍慢：用“提前 0.1 秒”或“延后 0.1 秒”。
- 歌词差很多秒，例如视频有片头：选“从这句开始…”，歌手唱到哪一句就点哪一句。整首歌词会一起对齐，下次播放也会记得。
- 查看信息：utadashi 把信息写到标准错误输出，从终端启动即可看到。

## 构建和测试

```sh
zig build                # 两个程序，输出到 zig-out/
zig build test check     # 测试，以及模块边界、文件大小和设计规范值检查
zig fmt --check build.zig src tools settings
```

测试会启动自己的 `dbus-daemon`。

## 许可证

utadashi 采用 GNU Affero General Public License 第 3 版或任何更新版本（AGPL-3.0-or-later），见 [LICENSE](../../LICENSE)。以下部分沿用各自的许可证：

| 部分 | 许可证 |
| --- | --- |
| [nanoui](../../vendor/nanoui)（经过修改，供窗口使用） | MIT，另有[它的第三方声明](../../vendor/nanoui/THIRD_PARTY_NOTICES.md) |
| [Lucide](https://lucide.dev) 图标 | [ISC；来自 Feather 的图标为 MIT](../../LICENSES/ISC-Lucide.txt) |
| 由 [OpenCC](https://github.com/BYVoid/OpenCC) 整理的汉字对照表 | [Apache-2.0](../../LICENSES/Apache-2.0-OpenCC.txt) |
| `protocols/blur.xml` | [LGPL-2.1-or-later](../../LICENSES/LGPL-2.1-or-later.txt) |
| `protocols/wlr-layer-shell-unstable-v1.xml` | 文件内的声明 |

## 截图

README 中的歌曲、歌手、封面和歌词是为了截图虚构的。壁纸是 KDE Plasma 的 Volna，作者 Nikita Babin，许可证为 [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/)；截图中含有这张壁纸的部分按同一许可证使用。
