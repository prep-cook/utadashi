#!/bin/sh
# Writes the source archive of HEAD and, built from it, the binary archive of this
# machine into the directory given.
#
# Binary archives are native builds only: a cross build would need the headers and
# libraries of the other architecture, so aarch64 is made on an aarch64 machine.
set -eu

[ $# -eq 1 ] || { echo "usage: $0 OUTPUT_DIRECTORY" >&2; exit 2; }
root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$1"
out=$(cd "$1" && pwd)
version=$(sed -n 's/^ *\.version = "\(.*\)",$/\1/p' "$root/build.zig.zon")
name=utadashi-$version
binary=$name-linux-$(uname -m)

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

git -C "$root" archive --format=tar --prefix="$name/" -o "$work/$name.tar" HEAD -- . ':(exclude)AGENTS.md' ':(exclude).gitignore'
tar -C "$work" -xf "$work/$name.tar"
gzip -9n <"$work/$name.tar" >"$out/$name.tar.gz"

(cd "$work/$name" && zig build -Doptimize=ReleaseSafe -Dcpu=baseline --prefix "$work/$binary")
said=$("$work/$binary/bin/utadashi" --version)
if [ "$said" != "utadashi $version" ]; then
	echo "$0: the program says '$said', build.zig.zon says $version" >&2
	exit 1
fi
tar -C "$work" --sort=name --owner=0 --group=0 --numeric-owner --mtime="@$(git -C "$root" log -1 --format=%ct)" -cf - "$binary" |
	gzip -9n >"$out/$binary.tar.gz"

echo "$out/$name.tar.gz"
echo "$out/$binary.tar.gz"
