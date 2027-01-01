#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 PACKAGE.deb" >&2
  exit 2
fi

package="$1"
[[ -f "$package" ]] || { echo "missing Debian package: $package" >&2; exit 1; }

package=$(realpath "$package")
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
root="$work/root"
control="$work/control"
mkdir -p "$root" "$control" "$work/home" "$work/cache" "$work/data" "$work/config"
dpkg-deb -e "$package" "$control"
# Only the audited, alternate-root-aware configure hook may run outside a chroot.
for name in preinst prerm postrm triggers; do
  test ! -e "$control/$name" && test ! -L "$control/$name"
done
test -f "$control/postinst" && test ! -L "$control/postinst"
sed '/^[[:space:]]*#/d; /^[[:space:]]*$/d' debian/calculator.postinst > "$work/expected-hook"
sed '/^[[:space:]]*#/d; /^[[:space:]]*$/d' "$control/postinst" > "$work/actual-hook"
cmp "$work/expected-hook" "$work/actual-hook"
deps=$(dpkg-deb -f "$package" Depends)
if [[ -n "$deps" ]]; then dpkg-checkbuilddeps -d "$deps" /dev/null; fi
# Verify the exact packaged font helper before executing its configure hook.
dpkg-deb -x "$package" "$work/inspect"
cmp src/infiltratr-common/cmake/InfiltratrEnsureExtendedFonts.sh "$work/inspect/System/Commands/Calculator/Ensure Fonts"
dpkg --force-not-root --force-depends --force-script-chrootless --log="$work/dpkg.log" --root "$root" --install "$package"
test "$(dpkg-query --admindir "$root/var/lib/dpkg" -W -f='${Status}' calculator)" = 'install ok installed'
test "$(find "$root/System/Resources/Fonts" -mindepth 2 -maxdepth 2 -type f -name '*.ttf' | wc -l)" -eq 23
export CALCULATOR_TEST_EXE="$root/Programs/Calculator"
test -x "$CALCULATOR_TEST_EXE"
export INFILTRATR_NATIVE_ROOT="$root"
export HOME="$work/home" XDG_CACHE_HOME="$work/cache" XDG_CONFIG_HOME="$work/config" XDG_DATA_HOME="$work/data"
export FONTCONFIG_FILE="$work/fonts.conf"
cat > "$FONTCONFIG_FILE" <<FONTCONFIG
<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
<fontconfig>
  <include>/etc/fonts/fonts.conf</include>
  <dir>$root/System/Resources/Fonts</dir>
  <cachedir>$work/cache/fontconfig</cachedir>
</fontconfig>
FONTCONFIG
fc-cache -f "$root/System/Resources/Fonts"

dbus-run-session -- xvfb-run -a bash -s -- <<'INNER'
set -euo pipefail

# The native installer relies on normal exit to flush instrumented GUI data.
# Exercise that production lifecycle independently of the later idle probes.
training_home="$(mktemp -d)"
trap 'rm -rf "$training_home"' EXIT
env CALCULATOR_NEW_INSTANCE=1 CALCULATOR_TRAINING_SECONDS=1 \
  XDG_DATA_HOME="$training_home" XDG_CONFIG_HOME="$training_home" \
  GTK_A11Y=none G_DEBUG=fatal-warnings \
  timeout 10s "$CALCULATOR_TEST_EXE"

measure_idle_cpu() {
  label="$1"
  shift
  log="$XDG_CACHE_HOME/calculator-idle-${label}.log"

  # Calculator-owned GTK warnings are product defects. Keep them fatal while
  # disabling only the absent accessibility bus in this headless environment.
  env GTK_A11Y=none G_DEBUG=fatal-warnings "$@" "$CALCULATOR_TEST_EXE" >"$log" 2>&1 &
  pid=$!
  sleep 5

  if ! kill -0 "$pid" 2>/dev/null; then
    cat "$log"
    echo "Linux Calculator exited during ${label} idle CPU smoke test." >&2
    exit 1
  fi

  start_ticks=$(awk '{print $14 + $15}' "/proc/$pid/stat")
  sleep 4
  end_ticks=$(awk '{print $14 + $15}' "/proc/$pid/stat")
  hz=$(getconf CLK_TCK)
  delta=$((end_ticks - start_ticks))
  limit=$((hz * 4 / 10))

  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true

  echo "Linux ${label} idle CPU ticks over 4 seconds: $delta (10% one-core limit: $limit)"
  if (( delta > limit )); then
    cat "$log"
    if [[ "$label" == "gl" ]] &&
       grep -Eq 'DRI3 error: Could not get DRI3 device|Ensure your X server supports DRI3' "$log"; then
      echo "::warning::Hosted X display has no usable DRI3 device; explicit GL startup remains diagnostic only."
    else
      echo "Linux Calculator consumed excessive CPU while idle with ${label} renderer selection." >&2
      exit 1
    fi
  fi
}

measure_idle_cpu default
measure_idle_cpu cairo GSK_RENDERER=cairo
measure_idle_cpu gl GSK_RENDERER=gl
INNER
