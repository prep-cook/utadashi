# AGENTS.md

This file is the single source of project rules. If another file disagrees, this one wins.
Read `docs/DESIGN.md` before changing anything a person sees.

utadashi floats synced lyrics over a Wayland desktop. It is one resident Zig 0.17.1 program, plus a settings program, also in Zig, that starts on demand.

## Boundaries

`zig build check` fails on any import or C library that this table does not list.

| Module | Owns | May import | C library |
|---|---|---|---|
| `types` | Track, lyrics, line and word values | nothing | none |
| `text` | Panel, tray and command strings in three languages | nothing | none |
| `hanzi` | Traditional Chinese characters to simplified, one to one | nothing | none |
| `menu` | The entries of the menu of the tray and of the panel | `text` | none |
| `preferences` | The settings a person chooses, one change to them, and previews | `types`, `text` | none |
| `timeline` | Current line, word and interlude from a time | `types` | none |
| `lyrics` | Parsing, title matching, script conversion | `types`, `hanzi` | expat, opencc |
| `session` | Current track, sequence number, which lyrics win | `types`, `timeline` | none |
| `bus` | The D-Bus connection | nothing | libdbus |
| `player` | Player choice, metadata, playback clock | `types`, `bus`, `hanzi` | none |
| `control` | D-Bus interface, tray, command line, whether the desktop is light or dark | `types`, `text`, `menu`, `bus` | none |
| `source` | Local files, lyric services and covers | `types`, `lyrics` | libcurl |
| `store` | Settings, autostart and KWin blur files, cache, choices, offsets, panel state | `types`, `preferences` | SQLite |
| `worker` | The worker thread, the search thread and their queues | `types`, `preferences`, `lyrics`, `source`, `store` | none |
| `paint` | Drawing one frame into a buffer | `types` | Pango, Cairo, FreeType |
| `overlay` | Surface, input, scale, outputs | `types` | libwayland |
| `link` | The socket between the two programs and its messages | `types`, `preferences` | none |
| `windows` | Starting the settings program, what its messages change, and what it is told | `types`, `preferences`, `session`, `worker`, `link` | none |
| `startup` | Signals, the paths of the program's files, and what was saved, before there is a panel | `types`, `preferences`, `bus`, `store`, `worker` | none |
| `scene` | What the panel, its menu and the list of lines show, hover and buttons, animations, input region, when to redraw | `types`, `text`, `menu`, `session`, `paint`, `overlay` | none |
| `main` | Wiring and the poll loop | all | none |

- The main thread draws and handles Wayland and D-Bus. The worker thread does file, network and database work.
- A module that needs something from outside its row takes it as a parameter; `main` passes it in.
- A new module needs a row here before it needs code.
- `settings/` is the front end: a second program drawn with nanoui. It may import `types`, `text`, `preferences`, `link` and `paint`, talks to the resident program only through `link`, and never opens the settings file, the database or the network.
- `vendor/nanoui` is upstream code with a few patches, described beside it. Change it only through a patch file. The resident program does not use it.

## Interface

- Panel sizes and colours come from `src/paint/tokens.zig`, those of the windows from `settings/theme.zig`. Pages of the windows only place the components listed in `docs/DESIGN.md`.
- Each component has one implementation. Change the component, not the page.
- `zig build check` fails on a raw size, colour or font size outside those sources.

## Code

- Write the simplest code that meets the current milestone. Add an option, layer or interface when a second real use exists.
- Keep one way to do each thing. When code is replaced, delete the old path in the same change.
- Name files and functions after what they do in this domain. `util`, `common`, `helper` and `misc` are not names.
- A file stays within 600 lines and a function within 80; `zig build check` enforces both. Split by responsibility.
- Validate outside data once, where it enters, then trust the types.
- Return named errors. Handle an error where something can be done about it, and never discard it silently.
- The owner of a resource frees it with `defer` or `deinit`, next to where it was acquired.
- Comments give the reason or the protocol fact that the code cannot show.

## Invariants

| | Rule |
|---|---|
| I1 | Drawing and Wayland events stay on the main thread; files, network and database on the worker thread. |
| I2 | The lyrics do not move while paused, without lyrics or hidden; the control bar still fades while paused. A change of state draws once, and the screen's refresh is the most that is committed. |
| I3 | Every change of song and every choice by hand raises the sequence number. A result under an older number is dropped. |
| I4 | A choice belongs to the title with its version, the artist and the length, not to the words searched for, and to the song the search was opened for. |
| I5 | When an output goes, the panel is made anew on another. The surface stays while the screen is locked. |
| I6 | A locked panel keeps a small lock that can be clicked, and a command unlocks it too. |
| I7 | Outside data is checked once, where it comes in. Only regular files are read, and sizes are limited: lyric file 1 MiB, network reply 2 MiB, unpacked 4 MiB; cover 5 MiB, received and unpacked. |

## Test versions

Until 0.1.0 a format may change without a migration, but a database of another version is left as it is, never deleted.

## Checks

Run before every commit: `zig build test`, `zig build check` and `zig fmt --check build.zig src tools settings`.

- GitHub runs the same three on every pull request (`.github/workflows/check.yml`). Tests that measure text need Noto Sans and Noto Sans CJK.
- A test names a behavior and fails when that behavior is removed.
- Screen lock, monitor changes, blur and audio sync need a person. Report them as unverified until one has checked.

## Changes

- One task, one worktree, and only the files the task lists.
- Return a change that grows to twice its expected size instead of finishing it.
- Code or data taken from elsewhere needs its licence in `LICENSES/`.
- Commits follow Conventional Commits in English, are signed, and carry no AI attribution.
- Releases are made by the maintainer.
