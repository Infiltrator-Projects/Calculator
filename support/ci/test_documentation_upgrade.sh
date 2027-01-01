#!/bin/sh
# Test the actual candidate package against its previous nested manual layout.
set -eu
package=$(realpath "$1")
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT HUP INT TERM
old="$work/old"
docs="$old/System/Resources/Documentation/Calculator"
mkdir -p "$old/DEBIAN" "$docs"
printf 'Package: calculator\nVersion: 0.0.0\nArchitecture: amd64\nMaintainer: Fixture <fixture@example.invalid>\nDescription: isolated old manual layout\n' > "$old/DEBIAN/control"
printf '%%PDF-1.4 old manual' > "$docs/Calculator-Manual.pdf"
dpkg-deb --root-owner-group --build "$old" "$work/old.deb" >/dev/null
system="$work/system"
mkdir -p "$system" "$work/control"
dpkg-deb -e "$package" "$work/control"
for hook in preinst prerm postrm triggers; do test ! -e "$work/control/$hook" && test ! -L "$work/control/$hook"; done
dpkg --force-not-root --log="$work/dpkg.log" --root "$system" --unpack "$work/old.deb" >/dev/null
printf 'personal document' > "$system/System/Resources/Documentation/Personal.pdf"
dpkg --force-not-root --log="$work/dpkg.log" --root "$system" --unpack "$package" >/dev/null
docs="$system/System/Resources/Documentation"
test ! -e "$docs/Calculator"
test "$(cat "$docs/Personal.pdf")" = 'personal document'
test "$(head -c 5 "$system/System/Resources/Manuals/Programs/Calculator.pdf")" = '%PDF-'
owner=$(dpkg-query --admindir "$system/var/lib/dpkg" --search /System/Resources/Manuals/Programs/Calculator.pdf)
test "$owner" = 'calculator: /System/Resources/Manuals/Programs/Calculator.pdf'
echo 'Calculator flat manual upgrade and old folder removal passed'
