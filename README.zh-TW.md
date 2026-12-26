<p align="center"><img src="assets/icons/hicolor/scalable/apps/utadashi.svg" width="120" alt="utadashi 的圖示"></p>

<h1 align="center">utadashi</h1>

<p align="center">KDE Plasma（Wayland）的桌面歌詞：正在播放的歌唱到哪裡，歌詞就亮到哪裡。</p>

<p align="center"><a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <b>繁體中文</b></p>

<p align="center">測試版 0.1.0-beta.5，只在 x86_64 電腦的 KDE Plasma 上試過。問題請回報到 <a href="https://github.com/prep-cook/utadashi/issues">Issues</a>。</p>

![桌面上的歌詞面板：一句較長的英文歌詞邊捲動邊隨歌聲亮起，唱得快的詞很快亮完，拖長音的詞慢慢亮，下面是中文翻譯](docs/screenshots/zh-TW/panel.webp)

歌詞有逐字時間時，依歌聲的快慢逐字亮起，否則逐行顯示。歌詞比面板寬時會捲動，有翻譯時顯示在下面。任何提供 MPRIS 介面的播放器都能用。

utadashi 以 Zig 編寫，視窗介面使用 [nanoui](https://github.com/justrach/nanoui)。

## 安裝

需要 Wayland 上的 KDE Plasma 和 Zig 0.17.1；相依的函式庫見[使用指南](docs/guide/zh-TW.md#需求)。從 [Releases](https://github.com/prep-cook/utadashi/releases) 下載原始碼，解壓縮後在該目錄執行：

```sh
zig build -Doptimize=ReleaseSafe --prefix ~/.local
~/.local/bin/utadashi
```

Gentoo 可以使用 [`packaging/gentoo`](packaging/gentoo) 裡的 ebuild，已用 Portage 建置過。`packaging/arch` 有 Arch Linux 的 `PKGBUILD`，尚未實際試過。

## 快速開始

1. 啟動 utadashi，再用播放器播放歌曲。
2. 拖動面板可以移動，在面板上轉動滑鼠滾輪可以縮放。
3. 滑鼠移到面板上會出現按鈕列，按右鍵開啟選單。
4. 鎖定後，點擊會穿過面板；把滑鼠移上去按小鎖頭即可解鎖。

<p align="center"><img src="docs/screenshots/zh-TW/menu.webp" width="720" alt="歌詞面板、上方的按鈕列和打開的右鍵選單"></p>

## 介面

### 歌詞不對或時間不準

- 不是這首歌的歌詞，或找不到歌詞：在選單選「選擇歌詞…」，改歌名或歌手再搜尋，預覽後挑一份，也可以指定本機歌詞檔。
- 歌詞差很多秒，例如影片有片頭：選「從這句開始…」，歌手唱到哪一句就點哪一句，整首歌詞會一起對齊。

<table>
<tr>
<td width="50%" valign="top"><img src="docs/screenshots/zh-TW/choose.webp" alt="選擇歌詞視窗：歌曲封面、四個搜尋結果和歌詞預覽"></td>
<td width="50%" valign="top"><img src="docs/screenshots/zh-TW/from-line.webp" alt="面板下方打開的歌詞清單：一句反白，下面另一句標著「現在顯示」"></td>
</tr>
</table>

### 三種背景

由上到下是毛玻璃、模糊和透明。毛玻璃和模糊會讓後面的畫面變得柔和，透明則看得清楚後面的內容。

<p align="center"><img src="docs/screenshots/zh-TW/backgrounds.webp" width="720" alt="同一句歌詞在三種背景上：毛玻璃有亮邊，模糊透出底下的顏色，透明看得見桌布的邊緣"></p>

### 設定

字型、顏色、背景、翻譯和歌詞來源都在設定視窗裡調整，上方的預覽用你的桌布顯示效果。另有「面板」和「一般」兩頁，管寬度、位置、介面語言和登入時啟動。

<table>
<tr>
<td width="50%" valign="top"><img src="docs/screenshots/zh-TW/settings-appearance.webp" alt="設定的外觀頁：預覽下方是字型、大小、文字顏色和背景"></td>
<td width="50%" valign="top"><img src="docs/screenshots/zh-TW/settings-lyrics.webp" alt="設定的歌詞頁：翻譯、前後句、繁簡轉換、整體時間和四個歌詞來源的順序"></td>
</tr>
</table>

### 上一句和下一句

想先看到下一句，可以讓面板同時顯示前後兩句。

<p align="center"><img src="docs/screenshots/zh-TW/context.webp" width="720" alt="面板中間是唱到一半的中文歌詞，上下是前一句和下一句"></p>

## 歌詞來源

歌詞來自網易雲音樂、酷狗音樂、QQ 音樂、LRCLIB 和 [AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db)。這些介面不是官方提供給 utadashi 使用的，隨時可能失效。搜尋時送出歌名和歌手，完整內容見[使用指南](docs/guide/zh-TW.md#送出的資料)。

## 尚未支援

GNOME、macOS、日文介面、影片字幕和音訊檔內嵌的歌詞。

## 更多

[使用指南](docs/guide/zh-TW.md)：命令列、檔案位置、本機歌詞、疑難排解、建置和測試。

## 授權

[AGPL-3.0-or-later](LICENSE)。第三方元件各自的授權見[使用指南](docs/guide/zh-TW.md#授權)。感謝 nanoui、AMLL TTML DB 和 Lucide。
