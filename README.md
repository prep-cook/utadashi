<p align="center"><img src="assets/icons/hicolor/scalable/apps/utadashi.svg" width="120" alt="The utadashi icon"></p>

<h1 align="center">utadashi</h1>

<p align="center">Desktop lyrics for KDE Plasma on Wayland that light up as the song is sung.</p>

<p align="center"><b>English</b> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a></p>

<p align="center">Test version 0.1.0-beta.4, tried on KDE Plasma with an x86_64 computer only. Report problems under <a href="https://github.com/prep-cook/utadashi/issues">Issues</a>.</p>

![The lyric panel on a desktop: a long Japanese line scrolls and lights up with the singing, quick words in a rush and held ones slowly, over an English translation](docs/screenshots/en/panel.webp)

Where the lyrics have word timing, the words light up as fast or as slowly as they are sung; other lyrics show line by line. Lines wider than the panel scroll. A translation shows underneath. Any player with an MPRIS interface works.

utadashi is written in Zig, and its windows are made with [nanoui](https://github.com/justrach/nanoui).

## Install

You need KDE Plasma on Wayland and Zig 0.17.1; the [guide](docs/guide/en.md#requirements) lists the libraries. Download the source from [Releases](https://github.com/prep-cook/utadashi/releases), unpack it and run in its directory:

```sh
zig build -Doptimize=ReleaseSafe --prefix ~/.local
~/.local/bin/utadashi
```

On Gentoo, use the ebuild in [`packaging/gentoo`](packaging/gentoo), which has been built with Portage. `packaging/arch` has a `PKGBUILD` that has not been tried yet.

## Quick start

1. Start utadashi, then play a song in your player.
2. Drag the panel to move it; turn the mouse wheel over it to resize it.
3. Point at the panel to see its buttons; right-click it for the menu.
4. A locked panel lets clicks through. To unlock it, point at it and click the small lock.

<p align="center"><img src="docs/screenshots/en/menu.webp" width="720" alt="The lyric panel with its button bar above it and the right-click menu open"></p>

## The interface

### Wrong lyrics or wrong timing

- The lyrics belong to another song, or none were found: choose **Choose lyrics…** in the menu, change the title or artist, search again and pick one after a preview. A lyrics file of your own works too.
- The timing is off by many seconds, as in a video with an intro: choose **Start from this line…** and click a line as the singer begins it. The rest follows.

<table>
<tr>
<td width="50%" valign="top"><img src="docs/screenshots/en/choose.webp" alt="The Choose lyrics window: the song's cover, four search results and a preview of the lyrics"></td>
<td width="50%" valign="top"><img src="docs/screenshots/en/from-line.webp" alt="The panel with the open list of the song's lines under it: one line is highlighted, and a lower one is marked Shown now"></td>
</tr>
</table>

### Three backgrounds

From top to bottom: Frosted, Blur and Clear. Frosted and Blur soften what is behind the panel; Clear leaves it sharp.

<p align="center"><img src="docs/screenshots/en/backgrounds.webp" width="720" alt="One line on the three backgrounds: Frosted has a light edge, Blur takes the colors behind it, Clear shows the edge in the wallpaper"></p>

### Settings

Set the font, colors, background, translation and lyric sources in the settings window; its preview shows the result on your wallpaper. The **Panel** and **General** pages hold width, placement, language and start at login.

<table>
<tr>
<td width="50%" valign="top"><img src="docs/screenshots/en/settings-appearance.webp" alt="Settings, Appearance page: the preview, then font, size, text colors and background"></td>
<td width="50%" valign="top"><img src="docs/screenshots/en/settings-lyrics.webp" alt="Settings, Lyrics page: translation, lines around, Chinese script, overall timing and the order of four lyric sources"></td>
</tr>
</table>

### The lines before and after

To see what comes next, have the panel show the previous and the next line.

<p align="center"><img src="docs/screenshots/en/context.webp" width="720" alt="The panel with a half sung line in the middle, the line before above it and the next below"></p>

## Lyric sources

Lyrics come from NetEase Music, KuGou Music, QQ Music, LRCLIB and [AMLL TTML DB](https://github.com/amll-dev/amll-ttml-db). These are unofficial uses of the services, which may stop working at any time. A search sends the song title and artist; the [guide](docs/guide/en.md#what-is-sent) has the full list.

## Not supported yet

GNOME, macOS, a Japanese interface, video captions and lyrics stored inside audio files.

## More

[Guide](docs/guide/en.md): command line, files, local lyrics, troubleshooting, building and testing.

## Licence

[AGPL-3.0-or-later](LICENSE). The [guide](docs/guide/en.md#licence) lists the licences of third-party parts. Thanks to nanoui, AMLL TTML DB and Lucide.
