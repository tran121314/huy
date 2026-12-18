#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: Building & archiving an iOS IPA requires macOS with Xcode installed." >&2
  exit 1
fi

BUNDLE_ID="${PRODUCT_BUNDLE_IDENTIFIER:-com.vandung.teleportationcam}"
TEAM_ID="${DEVELOPMENT_TEAM:-}"
EXPORT_PLIST="${EXPORT_OPTIONS_PLIST:-Configuration/ExportOptions-Development.plist}"
DERIVED_DATA="build/DerivedData"
ARCHIVE_PATH="build/TeleportationCam.xcarchive"
IPA_DIR="build/ipa"
STAGE_DIR="build/ipa-stage"

rm -rf "$ARCHIVE_PATH" "$IPA_DIR" "$STAGE_DIR"
mkdir -p build "$IPA_DIR"

detect_simulator_destination() {
  if [[ -n "${IOS_SIMULATOR_DESTINATION:-}" ]]; then
    echo "$IOS_SIMULATOR_DESTINATION"
    return
  fi
  local udid
  udid="$(xcrun simctl list devices available -j 2>/dev/null | python3 -c '
import json, sys
data = json.load(sys.stdin)
devices = data.get("devices", {})
for runtime in sorted(devices.keys(), reverse=True):
    if "iOS" not in runtime:
        continue
    for dev in devices[runtime]:
        if dev.get("isAvailable") and "iPhone" in dev.get("name", ""):
            print(dev["udid"])
            sys.exit(0)
' || true)"
  if [[ -n "$udid" ]]; then
    echo "platform=iOS Simulator,id=$udid"
  else
    echo ""
  fi
}

if [[ "${SKIP_TESTS:-0}" != "1" ]]; then
  SIM_DEST="$(detect_simulator_destination)"
  if [[ -n "$SIM_DEST" ]]; then
    echo "==> Running unit tests on Simulator ($SIM_DEST)..."
    TEST_FLAGS=(-project TeleportationCam.xcodeproj -scheme TeleportationCam -destination "$SIM_DEST" -derivedDataPath "$DERIVED_DATA" CODE_SIGNING_ALLOWED=NO)
    if [[ "${RUN_UI_TESTS:-0}" == "1" ]]; then
      xcodebuild test "${TEST_FLAGS[@]}"
    else
      xcodebuild test "${TEST_FLAGS[@]}" -only-testing:TeleportationCamTests
    fi
  else
    echo "==> No available iPhone Simulator runtime found; compiling tests for generic iOS Simulator..."
    xcodebuild build-for-testing       -project TeleportationCam.xcodeproj       -scheme TeleportationCam       -destination "generic/platform=iOS Simulator"       -derivedDataPath "$DERIVED_DATA"       CODE_SIGNING_ALLOWED=NO
  fi
fi

verify_ipa() {
  local ipa_file="$1"
  test -f "$ipa_file" && test -s "$ipa_file"
  unzip -l "$ipa_file" | grep -q "Payload/TeleportationCam.app/Info.plist"
  unzip -l "$ipa_file" | grep -q "Payload/TeleportationCam.app/TeleportationCam"
  shasum -a 256 "$ipa_file" | tee "${ipa_file}.sha256"
  echo "IPA ready at: $(pwd)/$ipa_file"
}

echo "==> Building Release archive..."
if [[ -n "$TEAM_ID" ]]; then
  ARCHIVE_CMD=(
    xcodebuild archive
    -project TeleportationCam.xcodeproj
    -scheme TeleportationCam
    -configuration Release
    -destination "generic/platform=iOS"
    -archivePath "$ARCHIVE_PATH"
    PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID"
    DEVELOPMENT_TEAM="$TEAM_ID"
    -allowProvisioningUpdates
  )
  if [[ -n "${CODE_SIGN_STYLE:-}" ]]; then
    ARCHIVE_CMD+=(CODE_SIGN_STYLE="$CODE_SIGN_STYLE")
  fi
  if [[ -n "${PROVISIONING_PROFILE_SPECIFIER:-}" ]]; then
    ARCHIVE_CMD+=(PROVISIONING_PROFILE_SPECIFIER="$PROVISIONING_PROFILE_SPECIFIER")
  fi
  if [[ -n "${CODE_SIGN_IDENTITY:-}" ]]; then
    ARCHIVE_CMD+=(CODE_SIGN_IDENTITY="$CODE_SIGN_IDENTITY")
  fi
  "${ARCHIVE_CMD[@]}"

  echo "==> Exporting signed IPA..."
  xcodebuild -exportArchive     -archivePath "$ARCHIVE_PATH"     -exportOptionsPlist "$EXPORT_PLIST"     -exportPath "$IPA_DIR"     -allowProvisioningUpdates

  SIGNED_IPA="$(find "$IPA_DIR" -maxdepth 1 -name "*.ipa" | head -n 1)"
  test -n "$SIGNED_IPA"
  verify_ipa "$SIGNED_IPA"
else
  echo "No DEVELOPMENT_TEAM provided; building real compiled arm64 unsigned IPA for Sideloadly / AltStore..."
  xcodebuild archive     -project TeleportationCam.xcodeproj     -scheme TeleportationCam     -configuration Release     -destination "generic/platform=iOS"     -archivePath "$ARCHIVE_PATH"     PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID"     CODE_SIGN_IDENTITY=""     CODE_SIGNING_REQUIRED=NO     CODE_SIGNING_ALLOWED=NO

  APP_BUNDLE="$ARCHIVE_PATH/Products/Applications/TeleportationCam.app"
  APP_BINARY="$APP_BUNDLE/TeleportationCam"
  test -d "$APP_BUNDLE" && test -f "$APP_BINARY"
  lipo -archs "$APP_BINARY" | grep -q "arm64"

  mkdir -p "$STAGE_DIR/Payload"
  ditto "$APP_BUNDLE" "$STAGE_DIR/Payload/TeleportationCam.app"
  codesign --force --deep --sign - "$STAGE_DIR/Payload/TeleportationCam.app"

  UNSIGNED_IPA="$IPA_DIR/TeleportationCam-unsigned.ipa"
  ditto -c -k --sequesterRsrc --keepParent "$STAGE_DIR/Payload" "$UNSIGNED_IPA"
  verify_ipa "$UNSIGNED_IPA"
fi
