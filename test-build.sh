#!/bin/sh
# Use a disposable checkout. Never launch an app or write into the real bundles.
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/agent-display-test.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
root="$tmp/checkout with spaces"
mkdir "$root"
cp build.sh Info.plist transparent.png *.c *.h *.m "$root/"
cd "$root"
app="Agent Display.app"
candidate="build/$app"

bundle_fingerprint() {
    for file in "$1/Contents/Info.plist" "$1/Contents/MacOS/AgentDisplay" "$1/Contents/_CodeSignature/CodeResources"; do
        /usr/bin/stat -f '%i %m %z' "$file"
        /usr/bin/shasum -a 256 "$file"
    done
}

expect_build_failure() {
    if ./build.sh "$@" >"$tmp/output" 2>&1; then
        echo "Unexpected build success for $*" >&2
        exit 1
    fi
}

./build.sh --help >/dev/null
expect_build_failure --build-onyl
grep -q 'Usage:' "$tmp/output"
expect_build_failure --build-only extra
grep -q 'Usage:' "$tmp/output"
test ! -e build
test ! -e "$app"

# A new checkout has no installation to touch. Run from outside the checkout.
(cd "$tmp" && "$root/build.sh" --build-only)
test ! -e "$app"
/usr/bin/codesign --verify --strict "$candidate"
bundle_fingerprint "$candidate" >"$tmp/first"

# Give each build a different version so an accidental copy is observable.
/usr/bin/plutil -replace CFBundleVersion -string 101 Info.plist
./build.sh
/usr/bin/codesign --verify --strict "$app"
bundle_fingerprint "$candidate" | cmp "$tmp/first" -
bundle_fingerprint "$app" >"$tmp/installed"
/usr/bin/shasum -a 256 build/Panel.o build/AgentDisplay build/Transparent.h >"$tmp/objects"

# An alias for the installed bundle must never become the test destination.
mv build "$tmp/saved-build"
ln -s . build
expect_build_failure --build-only
grep -q 'Cannot safely replace' "$tmp/output"
unlink build
mv "$tmp/saved-build" build
mv "$candidate" "$tmp/saved.app"
ln -s "../$app" "$candidate"
expect_build_failure --build-only
grep -q 'Cannot safely replace' "$tmp/output"
unlink "$candidate"
mv "$tmp/saved.app" "$candidate"

/usr/bin/plutil -replace CFBundleVersion -string 102 Info.plist
./build.sh --build-only
/usr/bin/codesign --verify --strict "$candidate"
test "$(/usr/bin/plutil -extract CFBundleVersion raw "$candidate/Contents/Info.plist")" = 102
test "$(/usr/bin/plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")" = 101
bundle_fingerprint "$candidate" >"$tmp/second"

# A compiler failure must leave both known-good apps in place.
printf '#error intentional failure\n' >Panel.c
expect_build_failure --build-only
grep -q 'intentional failure' "$tmp/output"
bundle_fingerprint "$candidate" | cmp "$tmp/second" -
bundle_fingerprint "$app" | cmp "$tmp/installed" -
/usr/bin/shasum -a 256 -c "$tmp/objects" >/dev/null
test -z "$(find build -name '.agent-display.*' -print)"
echo "PASS  Isolated build • options, symlinks, signatures, repeat build, compiler failure and installed app unchanged"
