# Shared by build.sh and publish.sh after they set root.
cd "$root"
app_name="Package Manager Manager"
executable="PMMApp"
helper_app_name="Package Manager Manager Menu"
helper_executable="PMMMenuBar"
control_executable="pmmctl"
identifier="${PRODUCT_BUNDLE_IDENTIFIER:-dev.mxcl.pmm}"
helper_identifier="${HELPER_BUNDLE_IDENTIFIER:-$identifier.menu}"
version="${MARKETING_VERSION:-}"
build="${CURRENT_PROJECT_VERSION:-1}"
icon="$root/Sources/PMMApp/Resources/AppIcon.icon"
assets="$root/Sources/PMMApp/Resources/Assets.xcassets"

die() {
  printf '%s\n' "$1" >&2
  exit 64
}

require_tool() {
  command -v "$1" >/dev/null || die "$1 is required"
}

package_version() {
  sed -n 's/^let appVersion = "\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)"$/\1/p' "$root/Package.swift"
}

version="${version:-$(package_version)}"
[[ -n "$version" ]] || die "Unable to read appVersion from Package.swift"

if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
  sign_identity="$CODESIGN_IDENTITY"
else
  sign_identity="$(
    security find-identity -v -p codesigning |
      awk -F '"' '/Developer ID Application/ { print $2; exit }'
  )"
  if [[ -z "$sign_identity" ]]; then
    sign_identity="$(
      security find-identity -v -p codesigning |
        awk -F '"' '/Apple Development/ { print $2; exit }'
    )"
  fi
  if [[ -z "$sign_identity" ]]; then
    sign_identity="-"
  fi
fi

# Build all three executables with the same SwiftPM invocation and settings.
build_app() {
  local bin_dir helper_app="$work/$helper_app_name.app"
  local app="$1" analytics_key="$2"
  shift 2
  swift build -c release "$@"
  bin_dir="$(swift build -c release "$@" --show-bin-path)"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Helpers" "$app/Contents/Library/LoginItems"
  mkdir -p "$helper_app/Contents/MacOS" "$helper_app/Contents/Resources"

  cp "$bin_dir/$executable" "$app/Contents/MacOS/$executable"
  ditto "$bin_dir/AppUpdater_AppUpdater.bundle" "$app/Contents/Resources/AppUpdater_AppUpdater.bundle"
  cp "$bin_dir/$helper_executable" "$helper_app/Contents/MacOS/$helper_executable"
  cp "$bin_dir/$control_executable" "$app/Contents/Helpers/$control_executable"

  mkdir -p "$work/assets"

  xcrun actool "$icon" "$assets" \
    --compile "$work/assets" \
    --platform macosx \
    --target-device mac \
    --minimum-deployment-target 26.0 \
    --app-icon AppIcon \
    --include-all-app-icons \
    --enable-on-demand-resources NO \
    --output-partial-info-plist "$work/IconInfo.plist" >/dev/null

  cp "$work/assets/Assets.car" "$app/Contents/Resources/Assets.car"
  ln -s ../../../../../Resources/Assets.car "$helper_app/Contents/Resources/Assets.car"
  curl --fail --location --retry 3 --output "$app/Contents/Resources/db.json" https://www.automicvault.com/db.json
  # Keep validation in JSON: discovery metadata contains nulls, which XML plists cannot represent.
  plutil -extract sources.db.formulas json -o /dev/null "$app/Contents/Resources/db.json" ||
    die "Downloaded db.json has an unexpected shape"
  "$bin_dir/$control_executable" compile-catalog \
    "$app/Contents/Resources/db.json" \
    "$app/Contents/Resources/package-catalog.json"
  ln -s ../../../../../Resources/db.json "$helper_app/Contents/Resources/db.json"

  cat > "$work/Info.plist.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>$app_name</string>
  <key>CFBundleExecutable</key>
  <string>$executable</string>
  <key>CFBundleIconName</key>
  <string>AppIcon</string>
  <key>NSAccentColorName</key>
  <string>AccentColor</string>
  <key>CFBundleIdentifier</key>
  <string>$identifier</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key>
      <string>$identifier</string>
      <key>CFBundleURLSchemes</key>
      <array>
        <string>pkgmgrmgr</string>
      </array>
    </dict>
  </array>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>$app_name</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>$version</string>
  <key>CFBundleSupportedPlatforms</key>
  <array>
    <string>MacOSX</string>
  </array>
  <key>CFBundleVersion</key>
  <string>$build</string>
  <key>LSMinimumSystemVersion</key>
  <string>26.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
EOF

  plutil -convert binary1 -o "$app/Contents/Info.plist" "$work/Info.plist.xml"
  cat > "$work/HelperInfo.plist.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>$helper_app_name</string>
  <key>CFBundleExecutable</key>
  <string>$helper_executable</string>
  <key>CFBundleIconName</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>$helper_identifier</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>$helper_app_name</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>$version</string>
  <key>CFBundleSupportedPlatforms</key>
  <array>
    <string>MacOSX</string>
  </array>
  <key>CFBundleVersion</key>
  <string>$build</string>
  <key>LSMinimumSystemVersion</key>
  <string>26.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
EOF

  plutil -convert binary1 -o "$helper_app/Contents/Info.plist" "$work/HelperInfo.plist.xml"
  [[ "$(plutil -extract CFBundleName raw -o - "$helper_app/Contents/Info.plist")" == "$helper_app_name" ]] ||
    die "Menu bar helper CFBundleName must be $helper_app_name"
  if [[ -n "$analytics_key" ]]; then
    plutil -insert PostHogAPIKey -string "$analytics_key" "$app/Contents/Info.plist"
    plutil -insert PostHogAPIKey -string "$analytics_key" "$helper_app/Contents/Info.plist"
  fi
  codesign "${codesign_args[@]}" "$helper_app" >/dev/null
  codesign "${codesign_args[@]}" "$app/Contents/Helpers/$control_executable" >/dev/null
  mv "$helper_app" "$app/Contents/Library/LoginItems/$helper_app_name.app"
  codesign "${codesign_args[@]}" "$app" >/dev/null
}
