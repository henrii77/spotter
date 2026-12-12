#!/bin/sh
# Builds Spotter.app from the release binary.
#   scripts/bundle.sh [OUT_DIR]     (default: .build)
# Signs with $SIGN_IDENTITY ("-" is ad hoc, "self" is the self-signed certificate), else the first
# code-signing identity in the keychain, else the self-signed certificate.
# macOS ties permissions (Microphone, Accessibility) to the signature. An ad hoc signature changes with
# each build, so each install loses them. A certificate keeps them across updates.
# The self-signed certificate is made on first use, in its own keychain ($SIGN_KEYCHAIN). It holds no
# personal data. If that keychain is lost, the next build makes a new one and macOS asks one more time.
set -eu
cd "$(dirname "$0")/.."

OUT=${1:-.build}
APP="$OUT/Spotter.app"
BUNDLE_ID=${BUNDLE_ID:-dev.raymarch.Raymarch}

# The password manager is a submodule; fetch it if this checkout has none.
[ "${SPOTTER_WITHOUT_VAULT:-${RAYMARCH_WITHOUT_VAULT:-0}}" = 1 ] || [ -f Vault/Package.swift ] || git submodule update --init Vault
swift build -c release --product spotter
BIN="$(swift build -c release --show-bin-path)/spotter"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/spotter"
cp assets/Unicode-LICENSE.txt "$APP/Contents/Resources/"

# Draw the icon described by [icon] in the user's config.
ICONSET=$(mktemp -d)/AppIcon.iconset
"$BIN" --iconset "$ICONSET"
iconutil -c icns -o "$APP/Contents/Resources/AppIcon.icns" "$ICONSET"
rm -rf "$(dirname "$ICONSET")"

BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 1)
COMMIT=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Spotter</string>
  <key>CFBundleDisplayName</key><string>Spotter</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleExecutable</key><string>spotter</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.$BUILD</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>RaymarchCommit</key><string>$COMMIT</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
  <key>NSAppleEventsUsageDescription</key><string>Spotter controls Spotify playback for the Spotify commands and reads the Finder selection for Taildrop, and has Finder empty the Trash for macos:empty_trash.</string>
  <key>NSBluetoothAlwaysUsageDescription</key><string>Spotter uses Bluetooth to discover nearby devices and connect or disconnect devices.</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocationUsageDescription</key><string>Spotter needs your location only because macOS gives Wi-Fi network names to apps with it, for the wifi commands.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>Spotter needs your location only because macOS gives Wi-Fi network names to apps with it, for the wifi commands.</string>
  <key>NSMicrophoneUsageDescription</key><string>Spotter records the microphone for the transcribe commands.</string>
</dict>
</plist>
EOF

SELF_NAME="Raymarch Self-Signed"
KEYCHAIN=${SIGN_KEYCHAIN:-$HOME/Library/Keychains/raymarch-signing.keychain-db}
KEYCHAIN_PASS=raymarch   # not a secret: the keychain holds only this certificate

# Makes the self-signed certificate if it is not there, and unlocks its keychain.
self_signed() {
  if ! security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -q "$SELF_NAME"; then
    T=$(mktemp -d)
    cat > "$T/cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $SELF_NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
    # The system openssl (LibreSSL): its PKCS12 is one that security can read.
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$T/cnf" -keyout "$T/key" -out "$T/crt" 2>/dev/null
    /usr/bin/openssl pkcs12 -export -inkey "$T/key" -in "$T/crt" -name "$SELF_NAME" -out "$T/id.p12" -passout "pass:$KEYCHAIN_PASS"
    rm -f "$KEYCHAIN"
    security create-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
    security set-keychain-settings "$KEYCHAIN"   # no lock after a time
    security import "$T/id.p12" -f pkcs12 -k "$KEYCHAIN" -P "$KEYCHAIN_PASS" -T /usr/bin/codesign >/dev/null
    # Lets codesign use the key with no dialog.
    security set-key-partition-list -S apple-tool:,apple: -s -k "$KEYCHAIN_PASS" "$KEYCHAIN" >/dev/null
    rm -rf "$T"
    echo "bundle: made the certificate \"$SELF_NAME\" in $KEYCHAIN; macOS asks for each permission one more time" >&2
  fi
  security unlock-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
}

IDENTITY=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk 'NR==1 && $2 ~ /^[0-9A-F]+$/ {print $2}')}
case "${IDENTITY:-self}" in
  self) self_signed; codesign --force --sign "$SELF_NAME" --keychain "$KEYCHAIN" "$APP" ;;
  -)    echo "bundle: signing ad hoc (permissions reset on every install)" >&2
        codesign --force --sign - "$APP" ;;
  *)    codesign --force --sign "$IDENTITY" "$APP" ;;
esac
echo "$APP"
