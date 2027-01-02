#!/usr/bin/env bash
set -euo pipefail

# Run from repository root. All temporary products stay in caller's build dir.
if [[ $# -ne 2 ]]; then
  echo "Usage: bash Tools/package-release.sh <derived-data-dir> <output-dir>" >&2
  exit 2
fi
derived="$1"
out="$2"
mkdir -p "$derived" "$out"
out="$(cd "$out" && pwd)"
derived="$(cd "$derived" && pwd)"
[[ ! -e "$out/MojiDeck-macOS.zip" && ! -e "$out/MojiDeck-macOS.zip.sha256" ]] || {
  echo "Output assets already exist; use a clean directory." >&2
  exit 1
}

# Native macOS build using both architectures; no Developer ID certificate assumed.
xcodebuild -project MojiDeck.xcodeproj -scheme MojiDeck \
  -destination 'platform=macOS' -derivedDataPath "$derived" \
  -configuration Release 'ARCHS=arm64 x86_64' ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY=- build
app="$derived/Build/Products/Release/MojiDeck.app"
test -d "$app"
test -f "$app/Contents/Info.plist"
verify_architectures() {
  local arch archs
  archs=$(lipo -archs "$1")
  for arch in arm64 x86_64; do
    [[ " $archs " == *" $arch "* ]] || { echo "Missing $arch in $1 ($archs)" >&2; exit 1; }
  done
}
verify_architectures "$app/Contents/MacOS/MojiDeck"
codesign --verify --deep --strict "$app"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
if [[ "${GITHUB_REF_TYPE:-}" == tag ]]; then
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "${GITHUB_REF_NAME:-}" == "v$version" ]] || {
    echo "Tag must match app version v$version" >&2
    exit 1
  }
fi
# Verify the embedded offline resources before creating a candidate.
resources="$app/Contents/Resources"
for model in DeckImage DeckText; do
  test -s "$resources/$model.mlmodelc/coremldata.bin"
done
cmp LICENSE "$resources/MojiDeck-LICENSE.txt"
for notice in MojiDeck/Notices/*.txt MojiDeck/Indexing/Models/{ChineseCLIP-LICENSE,ChineseCLIPVocab}.txt; do
  cmp "$notice" "$resources/${notice##*/}"
done
staging=$(mktemp -d)
trap 'rm -rf "$staging"' EXIT
ditto "$app" "$staging/MojiDeck.app"
mkdir "$staging/Licenses"
cp MojiDeck/Notices/*.txt MojiDeck/Indexing/Models/ChineseCLIP-LICENSE.txt "$staging/Licenses/"
cp Docs/Indexing.md "$staging/Licenses/Model-sources.md"
cat > "$staging/README.txt" <<'EOF'
MojiDeck for macOS
This is an automated, ad-hoc signed, unnotarized build.
Review license and distribution permissions, app signing and notarization
before publishing an official release. If the OS blocks launch, do not
disable security protections. See the GitHub project for release details.
EOF
ditto -c -k --norsrc --noextattr "$staging" "$out/MojiDeck-macOS.zip"
(
  cd "$out"
  shasum -a 256 MojiDeck-macOS.zip > MojiDeck-macOS.zip.sha256
  shasum -a 256 -c MojiDeck-macOS.zip.sha256
)
ditto -x -k "$out/MojiDeck-macOS.zip" "$staging/unpacked"
codesign --verify --deep --strict "$staging/unpacked/MojiDeck.app"
verify_architectures "$staging/unpacked/MojiDeck.app/Contents/MacOS/MojiDeck"
echo "Packaged MojiDeck $version"
