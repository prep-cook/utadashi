# Timing files

For checking by eye that the panel keeps within 100 ms of the player: `words.lrc` lights a word every 500 ms from 2.0, 6.0, 10.0 and 14.0 s, and `plain.lrc` starts a line at the same four times. Run `zig build fake-player`, then from the repository root (use `plain` for the other file; no audio file is needed, and the printed `pos` is the reference clock):

`printf 'track Timing|Fake||18000|file://%s/tests/data/words.flac\nplay\n' "$PWD" | zig-out/bin/fake-player plasma`
