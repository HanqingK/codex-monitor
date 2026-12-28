#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
command -v swift >/dev/null || { print -u2 "需要 Xcode Command Line Tools。"; exit 1; }
mkdir -p app/.build/release
# The menu bar sources `import MonitorCore`, so the module must exist before they
# compile. Core is still compiled into this binary below (same-module access to
# internal members); this only produces the interface on a clean checkout, where
# a prior test.sh run hasn't left it behind.
interface_dir=app/.build/release/Modules
if [ ! -f "$interface_dir/MonitorCore.swiftmodule" ] || [ -n "$(find app/Core -name '*.swift' -newer "$interface_dir/MonitorCore.swiftmodule" -print -quit)" ]; then
  mkdir -p "$interface_dir"
  swiftc -emit-library -static -module-name MonitorCore \
    -emit-module-path "$interface_dir/MonitorCore.swiftmodule" \
    app/Core/MonitorCore.swift app/Core/TaskPresentation.swift app/Core/AccountQuota.swift \
    -o "$interface_dir/libMonitorCore.a"
fi
# link directly without dsymutil; dsymutil can hang while the GUI session is busy/locked
swiftc -parse-as-library -O -module-name CodexMonitorMenu -I app/.build/release/Modules -I app/.build/release app/MenuBar/MenuBarApp.swift app/MenuBar/DesktopView.swift app/MenuBar/PreviewRender.swift app/Core/MonitorCore.swift app/Core/TaskPresentation.swift app/Core/AccountQuota.swift -o app/.build/release/CodexMonitorMenu
bundle="app/.build/release/CodexMonitorMenu.app"
rm -rf "$bundle"
mkdir -p $bundle/Contents/MacOS $bundle/Contents/Resources
cp app/.build/release/CodexMonitorMenu $bundle/Contents/MacOS/CodexMonitorMenu
cp app/Info.plist $bundle/Contents/Info.plist
cp app/Resources/AppIcon.png $bundle/Contents/Resources/AppIcon.png
cp app/Resources/MenuGlyph.png $bundle/Contents/Resources/MenuGlyph.png
mkdir -p "$bundle/Contents/Resources/Backend"
cp server.py live.py activity.py project_map.py account_quota.py index.html "$bundle/Contents/Resources/Backend/"
if [ -f app/Resources/AppIcon.icns ];then cp app/Resources/AppIcon.icns $bundle/Contents/Resources/AppIcon.icns; /usr/libexec/PlistBuddy -c 'Add :CFBundleIconFile string AppIcon' $bundle/Contents/Info.plist; fi
codesign --force --deep --sign - $bundle
print "Built: $PWD/$bundle"
