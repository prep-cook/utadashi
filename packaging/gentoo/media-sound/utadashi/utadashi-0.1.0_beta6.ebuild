# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

ZIG_SLOT="0.17"
inherit xdg zig

MY_PV=${PV/_beta/-beta.}

DESCRIPTION="Synced lyrics of the playing song over a Wayland desktop"
HOMEPAGE="https://github.com/prep-cook/utadashi"
SRC_URI="https://github.com/prep-cook/utadashi/releases/download/v${MY_PV}/${PN}-${MY_PV}.tar.gz"
S="${WORKDIR}/${PN}-${MY_PV}"

# nanoui, compiled into the settings program: MIT Apache-2.0 Unicode-3.0.
# Generated Wayland protocol code: HPND LGPL-2.1+. Lucide icons: ISC.
LICENSE="AGPL-3+ Apache-2.0 HPND ISC LGPL-2.1+ MIT Unicode-3.0"
SLOT="0"
KEYWORDS="~amd64"
# Some tests compare pixels, which depend on the fonts that are installed.
RESTRICT="test"

DEPEND="
	app-i18n/opencc:=
	dev-db/sqlite:3
	dev-libs/expat
	dev-libs/glib:2
	dev-libs/wayland
	media-libs/fontconfig
	media-libs/freetype
	net-misc/curl
	sys-apps/dbus
	x11-libs/cairo
	x11-libs/pango
"
# The settings program loads GTK, GIO and OpenGL with dlopen.
RDEPEND="
	${DEPEND}
	gui-libs/gtk:4[wayland]
	media-libs/libglvnd
"
BDEPEND="
	>=dev-libs/wayland-protocols-1.45
	dev-util/wayland-scanner
"

src_install() {
	zig_src_install

	# The licences are in the repository already.
	rm -r "${ED}"/usr/share/licenses || die
}
