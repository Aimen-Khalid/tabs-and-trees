#!/bin/zsh
# Builds "Tabs & Trees.app" in this folder for Apple and Intel Macs. It needs Apple's command line tools: xcode-select --install
set -e
cd "${0:A:h}"
# Some versions of Apple's command line tools have a newest kit that cannot build SwiftUI. Then the one before it is used.
if [[ -z "$SDKROOT" ]] && ! print 'import SwiftUI\nstruct A: View { @State var b = 1; var body: some View { Text("\\(b)") } }' | swiftc -typecheck - 2>/dev/null; then
  older=("$(xcode-select -p)"/SDKs/MacOSX<14-26>*.sdk(Nn)); (( $#older )) && export SDKROOT="$older[-1]"
fi
work=$(mktemp -d); app="$work/Tabs & Trees.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$work/icon.iconset"
for chip in arm64 x86_64; do
  swiftc -swift-version 5 -parse-as-library -O -target $chip-apple-macosx14.0 Sources/*.swift -o "$work/$chip"
done
lipo -create "$work/arm64" "$work/x86_64" -output "$app/Contents/MacOS/Tabs & Trees"
swiftc icon.swift -o "$work/icon" && "$work/icon" "$work/icon.iconset" && iconutil -c icns "$work/icon.iconset" -o "$app/Contents/Resources/icon.icns"
cp Info.plist "$app/Contents/Info.plist"
codesign -s - --force "$app"
ditto "$app" "Tabs & Trees.app"
echo "Built $PWD/Tabs & Trees.app"
