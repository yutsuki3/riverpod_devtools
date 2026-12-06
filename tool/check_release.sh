#!/usr/bin/env bash
set -euo pipefail

# Checks that the package is ready to publish, from the tree it will be
# published from. Run it after tool/release.sh and right before
# `flutter pub publish`; CI runs it too (.github/workflows/release-check.yml).
#
#   1. The version is the same everywhere release.sh writes it, and the
#      CHANGELOG has an entry for it.
#   2. The extension build has been copied into the package, and the archive
#      `pub publish` would upload holds every one of its files, unchanged.
#      (The published 1.4.0 lacked the build's fonts, manifests and icons.)
#   3. `pub publish --dry-run` passes with no warnings.
#
# Usage: tool/check_release.sh
# Uses the same Flutter launcher as release.sh (FLUTTER, else fvm, else flutter).

root_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pkg_dir="$root_dir/packages/riverpod_devtools"
ext_dir="$root_dir/packages/riverpod_devtools_extension"
build_dest="$pkg_dir/extension/devtools/build"

if [[ -n "${FLUTTER:-}" ]]; then
  flutter_cmd="$FLUTTER"
elif command -v fvm >/dev/null 2>&1; then
  flutter_cmd="fvm flutter"
else
  flutter_cmd="flutter"
fi

failures=0
fail() {
  echo "FAIL: $*" >&2
  failures=$((failures + 1))
}

# --- 1. Version -------------------------------------------------------------

version="$(sed -n 's/^version: //p' "$pkg_dir/pubspec.yaml")"
echo "==> Checking version $version"

check_contains() { # <file> <fixed string> <what>
  if ! grep -qF -- "$2" "$1"; then
    fail "${1#"$root_dir"/}: $3 is not $version"
  fi
}
check_contains "$pkg_dir/extension/devtools/config.yaml" "version: $version" "version"
check_contains "$ext_dir/pubspec.yaml" "version: $version" "version"
check_contains "$pkg_dir/lib/src/mcp_constants.dart" \
  "riverpodDevToolsVersion = '$version';" "riverpodDevToolsVersion"
check_contains "$pkg_dir/README.md" "riverpod_devtools: ^$version" "the install snippet"
if ! grep -qx "## $version" "$pkg_dir/CHANGELOG.md"; then
  fail "CHANGELOG.md has no '## $version' entry"
fi

# --- 2. Extension build in the archive ----------------------------------------

echo "==> Checking the extension build in the package archive"
if [[ ! -f "$build_dest/index.html" || ! -f "$build_dest/main.dart.js" ]]; then
  fail "no extension build in ${build_dest#"$root_dir"/} — run tool/release.sh $version first"
else
  if [[ -d "$ext_dir/build/web" ]] && ! diff -rq "$ext_dir/build/web" "$build_dest" >/dev/null; then
    fail "${build_dest#"$root_dir"/} differs from the extension's build/web — run tool/release.sh $version again"
  fi

  work="$(mktemp -d)"
  trap 'rm -rf "$work"' EXIT
  (cd "$pkg_dir" && $flutter_cmd pub publish --to-archive="$work/package.tar.gz" >"$work/archive.log" 2>&1) || {
    cat "$work/archive.log" >&2
    fail "could not build the package archive"
  }
  if [[ -f "$work/package.tar.gz" ]]; then
    mkdir "$work/archive"
    tar xzf "$work/package.tar.gz" -C "$work/archive"
    archived="$work/archive/extension/devtools/build"
    # Every build file must be in the archive with the same content. pub
    # never publishes hidden files (such as .last_build_id), so skip those.
    missing="$(cd "$build_dest" && find . -type f -not -path '*/.*' | sort | while read -r f; do
      if [[ ! -f "$archived/$f" ]]; then echo "  missing: ${f#./}"
      elif ! cmp -s "$f" "$archived/$f"; then echo "  changed: ${f#./}"
      fi
    done)"
    if [[ -n "$missing" ]]; then
      echo "$missing" >&2
      fail "the package archive does not hold the extension build as built"
    else
      echo "    $(cd "$build_dest" && find . -type f -not -path '*/.*' | wc -l | tr -d ' ') build files, all in the archive"
    fi
  fi
fi

# --- 3. pub publish --dry-run -------------------------------------------------

echo "==> Running pub publish --dry-run"
# Exits non-zero on any warning as well as on errors.
if ! (cd "$pkg_dir" && $flutter_cmd pub publish --dry-run); then
  fail "pub publish --dry-run reported warnings or errors"
fi

if ((failures > 0)); then
  echo "==> $failures check(s) failed — do not publish." >&2
  exit 1
fi
echo "==> Ready to publish $version from this tree."
