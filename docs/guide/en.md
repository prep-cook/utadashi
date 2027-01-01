# utadashi guide

[Back to the README](../../README.md)

## Requirements

- The panel needs the layer-shell protocol. Compositors other than KWin have not been tested.
- A system tray, for the tray icon.
- To run: D-Bus, Expat, OpenCC, libcurl, SQLite, Pango with cairo, FreeType, Fontconfig and the Wayland client library; the settings and lyric choosing windows also need GTK 4.
- To build: the development files of these libraries except GTK, `pkg-config`, `wayland-scanner` and `wayland-protocols` 1.45 or later.

Add `~/.local/bin` to your `PATH` to run `utadashi` by name and to start it from the application launcher.

## Using it

- On the first start the panel appears near the top of the screen and shows **Waiting for playback**.
- The buttons are, in order: choose lyrics, lock, smaller, larger, earlier, later, settings, more and quit.
- Right-clicking the tray icon opens the menu too; clicking the icon hides or shows the panel.
- You can also unlock with **Unlock** in the tray menu or with `utadashi unlock`.
- To start at login, turn on **Settings…** > **General** > **Start when you log in**.
- **Blur strength** is a KWin setting: changing it changes the blur of the whole desktop.

## Lyrics

- Over a gap of 5 seconds or more, the panel counts down to the next line.
- Chinese lyrics and translations can be converted between Simplified and Traditional.
- utadashi remembers the lyrics and the timing you chose for each song.
- If every song is early or late, as with Bluetooth headphones, change **Overall timing** in **Settings…** > **Lyrics**.
- The lyric choosing window can mark a song as having none (**Mark as having no lyrics**). **Try other lyrics** in the menu drops the ones shown and looks again.
- For a NetEase or QQ Music song, hand-timed lyrics from AMLL TTML DB are used when it has them.
- You can switch each source off and change their order in **Settings…** > **Lyrics**.

### Lyric files

`.ttml` and `.lrc` files are read. A file named after the audio file, such as `song.ttml` or `song.lrc` beside `song.flac`, is used before any online result, unless you chose other lyrics for the song.

## Command line

| Command | Effect |
| --- | --- |
| `utadashi` | Start, or show the panel of the one already running |
| `utadashi lock` | Lock the panel, so clicks go to the window below |
| `utadashi unlock` | Unlock the panel |
| `utadashi show` | Show the panel |
| `utadashi hide` | Hide the panel |
| `utadashi next-output` | Move the panel to the next monitor |
| `utadashi reset-position` | Put the panel back at its first place |
| `utadashi probe` | Print what the players announce, until Ctrl+C |
| `utadashi --version` | Print the version |
| `utadashi --help` | Print the help |

## Where things are kept

| Path | Holds |
| --- | --- |
| `~/.config/utadashi/config.json` | Settings |
| `~/.local/share/utadashi/utadashi.db` | Position, lock, your choices and timing for songs, and up to 64 MiB of cached lyrics |
| `~/.config/autostart/io.github.prep_cook.utadashi.desktop` | Present while **Start when you log in** is on |
| `$XDG_RUNTIME_DIR/utadashi-cover/` | A cover that the lyric choosing window needed as a file |

`XDG_CONFIG_HOME` and `XDG_DATA_HOME` are honored.

## What is sent

| Source | Sent to it |
| --- | --- |
| NetEase Music, QQ Music, LRCLIB | The song title and artist to search, then the number of a result to fetch its lyrics |
| KuGou Music | The song title, artist and length to search, then the number and access key of a result |
| AMLL TTML DB, on GitHub, or jsDelivr when GitHub cannot be reached | Only the NetEase or QQ Music number of the song |

What you type in the lyric choosing window is searched in the same way. While that window is open, utadashi also loads the song's cover from the address your player gives. Nothing else about you or your music is sent. A service sees your IP address, as with any connection.

## Troubleshooting

- The panel is gone: run `utadashi show`, then `utadashi reset-position`.
- Clicks pass through it: run `utadashi unlock`.
- It keeps waiting while a song plays: run `utadashi probe`. If the song does not appear, the player does not announce it over MPRIS.
- Wrong lyrics, or none: choose **Choose lyrics…**.
- Timing is a little off: use **Earlier by 0.1 s** or **Later by 0.1 s**.
- Timing is off by many seconds, as in a video with an intro: choose **Start from this line…**, then click a line as the singer begins it. The rest follows, and the song keeps it.
- Messages: utadashi writes them to standard error. Start it from a terminal to read them.

## Building and testing

```sh
zig build                # both programs, into zig-out/
zig build test check     # tests, module boundaries, sizes and design values
zig fmt --check build.zig src tools settings
```

The tests start their own `dbus-daemon`.

## Licence

utadashi is licensed under the GNU Affero General Public License, version 3 or any later version (AGPL-3.0-or-later). See [LICENSE](../../LICENSE). These parts keep their own licences:

| Part | Licence |
| --- | --- |
| [nanoui](../../vendor/nanoui), modified, used by the windows | MIT, with [its own third-party notices](../../vendor/nanoui/THIRD_PARTY_NOTICES.md) |
| [Lucide](https://lucide.dev) icons | [ISC, and MIT for icons from Feather](../../LICENSES/ISC-Lucide.txt) |
| A Chinese character table derived from [OpenCC](https://github.com/BYVoid/OpenCC) | [Apache-2.0](../../LICENSES/Apache-2.0-OpenCC.txt) |
| `protocols/blur.xml` | [LGPL-2.1-or-later](../../LICENSES/LGPL-2.1-or-later.txt) |
| `protocols/wlr-layer-shell-unstable-v1.xml` | The notice in the file |

## Screenshots

The songs, artists, covers and lyrics in the README were made up for the pictures. The wallpaper is Volna from KDE Plasma by Nikita Babin, licensed [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/); the parts of the pictures that contain it are shared under the same licence.
