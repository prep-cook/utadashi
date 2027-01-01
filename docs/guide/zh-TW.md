# utadashi 使用指南

[回到 README](../../README.zh-TW.md)

## 需求

- 面板需要 layer-shell 協定。KWin 以外的合成器沒有測試過。
- 系統匣，用來顯示系統匣圖示。
- 執行：D-Bus、Expat、OpenCC、libcurl、SQLite、Pango 和 cairo、FreeType、Fontconfig、Wayland 用戶端函式庫；設定和選擇歌詞視窗另需 GTK 4。
- 建置：上述函式庫（GTK 除外）的開發檔案、`pkg-config`、`wayland-scanner`，以及 1.45 以上的 `wayland-protocols`。

把 `~/.local/bin` 加入 `PATH`，才能直接輸入 `utadashi`，或從應用程式啟動器開啟。

## 操作

- 第一次啟動時，面板出現在螢幕上方並顯示「等待播放」。
- 按鈕列依序是選擇歌詞、鎖定、縮小、放大、提前、延後、設定、更多和結束。
- 在系統匣圖示上按右鍵也能開啟選單；按一下圖示可以隱藏或顯示面板。
- 解鎖還可以用系統匣選單的「解除鎖定」或 `utadashi unlock`。
- 要在登入時啟動，開啟「設定…」>「一般」>「登入時自動啟動」。
- 「模糊強度」是 KWin 的設定，調整後整個桌面的模糊都會改變。

## 歌詞

- 兩句之間空 5 秒以上時，面板倒數到下一句。
- 中文歌詞和翻譯可以繁簡轉換。
- utadashi 記住每首歌選過的歌詞和時間調整。
- 如果每首歌都偏早或偏晚（例如使用藍牙耳機時），在「設定…」>「歌詞」調整「整體時間」。
- 在選擇歌詞視窗可以「標記為無歌詞」。選單的「更換歌詞」丟棄目前的歌詞，再找一次。
- 網易雲音樂或 QQ 音樂的歌曲，如果 AMLL TTML DB 有人工製作的逐字歌詞，就改用它。
- 可以在「設定…」>「歌詞」逐一關閉來源或調整順序。

### 本機歌詞檔

支援 `.ttml` 和 `.lrc`。和音訊檔同名的歌詞檔（例如 `song.flac` 旁的 `song.ttml` 或 `song.lrc`）優先於線上結果；你為這首歌另外選過歌詞時除外。

## 命令列

| 指令 | 作用 |
| --- | --- |
| `utadashi` | 啟動；已在執行時顯示面板 |
| `utadashi lock` | 鎖定面板，點擊會穿過面板 |
| `utadashi unlock` | 解除鎖定 |
| `utadashi show` | 顯示面板 |
| `utadashi hide` | 隱藏面板 |
| `utadashi next-output` | 將面板移至下一個螢幕 |
| `utadashi reset-position` | 將面板放回預設位置 |
| `utadashi probe` | 持續列出播放器回報的內容，按 Ctrl+C 結束 |
| `utadashi --version` | 顯示版本 |
| `utadashi --help` | 顯示說明 |

## 設定和資料的位置

| 路徑 | 內容 |
| --- | --- |
| `~/.config/utadashi/config.json` | 設定 |
| `~/.local/share/utadashi/utadashi.db` | 面板位置、上鎖狀態、每首歌的選擇和時間調整，以及最多 64 MiB 的歌詞快取 |
| `~/.config/autostart/io.github.prep_cook.utadashi.desktop` | 開啟「登入時自動啟動」時存在 |
| `$XDG_RUNTIME_DIR/utadashi-cover/` | 選擇歌詞視窗需要存成檔案的封面 |

支援 `XDG_CONFIG_HOME` 和 `XDG_DATA_HOME`。

## 送出的資料

| 來源 | 送出的資料 |
| --- | --- |
| 網易雲音樂、QQ 音樂、LRCLIB | 搜尋時送出歌名和歌手；取歌詞時送出搜尋結果的編號 |
| 酷狗音樂 | 搜尋時送出歌名、歌手和長度；取歌詞時送出結果的編號和存取金鑰 |
| AMLL TTML DB（GitHub；連不上時改用 jsDelivr） | 只送出歌曲在網易雲音樂或 QQ 音樂的編號 |

在選擇歌詞視窗輸入的內容也照上表搜尋。這個視窗開啟時，utadashi 還會從播放器提供的網址載入歌曲封面。除此之外，不送出任何關於你或你音樂的資料。和所有網路連線一樣，服務端看得到你的 IP 位址。

## 疑難排解

- 面板不見了：執行 `utadashi show`，再執行 `utadashi reset-position`。
- 點不到面板：執行 `utadashi unlock`。
- 播放中仍顯示「等待播放」：執行 `utadashi probe`。如果沒有列出這首歌，代表播放器沒有透過 MPRIS 回報。
- 歌詞不對或沒有歌詞：用「選擇歌詞…」。
- 歌詞稍快或稍慢：用「提前 0.1 秒」或「延後 0.1 秒」。
- 歌詞差很多秒，例如影片有片頭：選「從這句開始…」，歌手唱到哪一句就點哪一句。整首歌詞會一起對齊，下次播放也會記得。
- 查看訊息：utadashi 把訊息寫到標準錯誤輸出，從終端機啟動即可看到。

## 建置和測試

```sh
zig build                # 兩個程式，輸出到 zig-out/
zig build test check     # 測試，以及模組邊界、檔案大小和設計規範值檢查
zig fmt --check build.zig src tools settings
```

測試會啟動自己的 `dbus-daemon`。

## 授權

utadashi 採用 GNU Affero General Public License 第 3 版或任何更新版本（AGPL-3.0-or-later），見 [LICENSE](../../LICENSE)。以下部分沿用各自的授權：

| 部分 | 授權 |
| --- | --- |
| [nanoui](../../vendor/nanoui)（經修改，供視窗使用） | MIT，另有[它的第三方聲明](../../vendor/nanoui/THIRD_PARTY_NOTICES.md) |
| [Lucide](https://lucide.dev) 圖示 | [ISC；取自 Feather 的圖示為 MIT](../../LICENSES/ISC-Lucide.txt) |
| 由 [OpenCC](https://github.com/BYVoid/OpenCC) 整理的漢字對照表 | [Apache-2.0](../../LICENSES/Apache-2.0-OpenCC.txt) |
| `protocols/blur.xml` | [LGPL-2.1-or-later](../../LICENSES/LGPL-2.1-or-later.txt) |
| `protocols/wlr-layer-shell-unstable-v1.xml` | 檔案內的聲明 |

## 截圖

README 中的歌曲、歌手、封面和歌詞是為了截圖虛構的。桌布是 KDE Plasma 的 Volna，作者 Nikita Babin，授權 [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/)；截圖中含有這張桌布的部分依同一授權使用。
