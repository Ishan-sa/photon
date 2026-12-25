#!/bin/zsh
# Builds Photon for distribution: a release build, signed with a Developer ID Application identity
# (hardened runtime, secure timestamp), notarized by Apple and stapled.
#
#   PHOTON_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
#   PHOTON_NOTARY_PROFILE=photon-notary \
#   scripts/release.sh [--sign-only]
#
#   PHOTON_SIGN_IDENTITY   the signing identity, as `security find-identity -v -p codesigning` lists it
#                          (the full name, or its 40-character SHA-1 hash)
#   PHOTON_NOTARY_PROFILE  a notarytool keychain profile, made once with `xcrun notarytool store-credentials`
#   --sign-only            build and sign, skip notarizing and stapling (to check the identity works)
#
# Output, in dist/:
#   Photon-<version>.zip         the notarized, stapled Photon.app (photon-cli and photon-mcp inside it)
#   photon-tools-<version>.zip   photon-cli and photon-mcp on their own, the same signed binaries
# Nothing is pushed or uploaded anywhere except the notarization submission to Apple.
set -euo pipefail
cd "$(dirname "$0")/.."

sign_only=0
for arg in "$@"; do
  case "$arg" in
    --sign-only) sign_only=1 ;;
    -h|--help) sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $arg (see --help)" >&2; exit 64 ;;
  esac
done

identity="${PHOTON_SIGN_IDENTITY:-}"
profile="${PHOTON_NOTARY_PROFILE:-}"
entitlements="Resources/Photon.entitlements"

# ---------------------------------------------------------------------------------------------
# Preflight: say exactly what's missing, change nothing, and stop.
# ---------------------------------------------------------------------------------------------
problems=()

for tool in swift codesign ditto /usr/libexec/PlistBuddy; do
  command -v "$tool" >/dev/null 2>&1 || problems+=("Command not found: $tool (install Xcode, then run: sudo xcode-select -s /Applications/Xcode.app)")
done
for tool in notarytool stapler; do
  xcrun --find "$tool" >/dev/null 2>&1 || problems+=("xcrun can't find $tool (install Xcode 14 or later and select it with xcode-select)")
done

if [[ -z "$identity" ]]; then
  problems+=("PHOTON_SIGN_IDENTITY isn't set.

    You need a \"Developer ID Application\" certificate, which needs a paid Apple Developer Program
    membership, and only the account holder can create one:
      1. Xcode ▸ Settings ▸ Accounts ▸ (your team) ▸ Manage Certificates… ▸ + ▸ Developer ID Application
         (or https://developer.apple.com/account/resources/certificates ▸ + ▸ Developer ID Application,
         then double-click the downloaded .cer so it lands in your login keychain next to its private key).
      2. Find its name:
           security find-identity -v -p codesigning
         It looks like: \"Developer ID Application: Your Name (ABCDE12345)\".
      3. export PHOTON_SIGN_IDENTITY=\"Developer ID Application: Your Name (ABCDE12345)\"")
elif ! security find-identity -v -p codesigning | grep -Fq -- "$identity"; then
  problems+=("PHOTON_SIGN_IDENTITY is \"$identity\", but no valid codesigning identity by that name (or hash) is in your keychains.
    These are the ones that are:
$(security find-identity -v -p codesigning | sed 's/^/      /')
    Use the full \"Developer ID Application: …\" name (an \"Apple Development\" identity can't be notarized).")
elif [[ "$identity" != *"Developer ID Application"* && ! "$identity" =~ '^[0-9A-Fa-f]{40}$' ]]; then
  problems+=("PHOTON_SIGN_IDENTITY is \"$identity\", which isn't a Developer ID Application identity. Notarization only accepts Developer ID Application signatures.")
fi

if (( ! sign_only )); then
  if [[ -z "$profile" ]]; then
    problems+=("PHOTON_NOTARY_PROFILE isn't set.

    notarytool reads your Apple credentials from a keychain profile you create once:
      With an app-specific password (make one at https://account.apple.com ▸ Sign-In and Security ▸
      App-Specific Passwords):
        xcrun notarytool store-credentials photon-notary --apple-id you@example.com --team-id ABCDE12345
      or with an App Store Connect API key (Users and Access ▸ Integrations ▸ Team Keys):
        xcrun notarytool store-credentials photon-notary --key AuthKey_XXXXXXXXXX.p8 --key-id XXXXXXXXXX --issuer <issuer-uuid>
      It asks for the password and stores it in your login keychain. Then:
        export PHOTON_NOTARY_PROFILE=photon-notary
    (Or run with --sign-only to build and sign without notarizing.)")
  elif ! xcrun notarytool history --keychain-profile "$profile" >/dev/null 2>&1; then
    problems+=("PHOTON_NOTARY_PROFILE is \"$profile\", but notarytool can't use it (no such keychain profile, wrong credentials, or no network).
    Check it with:  xcrun notarytool history --keychain-profile \"$profile\"
    Recreate it with:  xcrun notarytool store-credentials \"$profile\" --apple-id you@example.com --team-id ABCDE12345")
  fi
fi

[[ -f "$entitlements" ]] || problems+=("$entitlements is missing.")

if (( ${#problems} )); then
  echo "scripts/release.sh can't make a release yet. Nothing was built or signed." >&2
  echo >&2
  i=1
  for p in "${problems[@]}"; do
    echo "$i. $p" >&2
    echo >&2
    (( i++ ))
  done
  exit 1
fi

# ---------------------------------------------------------------------------------------------
# Build
# ---------------------------------------------------------------------------------------------
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
bundle_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" Resources/Info.plist)
dist="dist"
app="$dist/Photon.app"

echo "==> Building Photon $version (release)"
scripts/build-app.sh --no-install            # release builds of all three products, assembled into build/Photon.app
rm -rf "$dist"
mkdir -p "$dist"
ditto build/Photon.app "$app"

# ---------------------------------------------------------------------------------------------
# Sign, inside out: the tools, then the app (which signs its main executable)
# ---------------------------------------------------------------------------------------------
sign() {
  codesign --force --timestamp --options runtime --entitlements "$entitlements" --sign "$identity" "$@"
}
echo "==> Signing with \"$identity\""
for tool in photon-cli photon-mcp photon-droplet; do
  sign --identifier "$bundle_id.$tool" "$app/Contents/MacOS/$tool"
done
sign "$app"

echo "==> Checking the signature"
codesign --verify --deep --strict --verbose=2 "$app"
for bin in Photon photon-cli photon-mcp photon-droplet; do
  flags=$(codesign -d --verbose=2 "$app/Contents/MacOS/$bin" 2>&1 | sed -n 's/.*flags=\(0x[0-9a-f]*\)(\(.*\)).*/\2/p')
  [[ "$flags" == *runtime* ]] || { echo "error: $bin isn't signed with the hardened runtime (flags: $flags)" >&2; exit 1; }
done

if (( sign_only )); then
  ditto -c -k --keepParent "$app" "$dist/Photon-$version-unnotarized.zip"
  echo "Signed, not notarized: $dist/Photon-$version-unnotarized.zip (Gatekeeper will still block it on other Macs)."
  exit 0
fi

# ---------------------------------------------------------------------------------------------
# Notarize and staple
# ---------------------------------------------------------------------------------------------
submission="$dist/Photon-$version-notarize.zip"
ditto -c -k --keepParent "$app" "$submission"
echo "==> Submitting to Apple's notary service (this usually takes a few minutes)"
log="$dist/notarytool.log"
set +e
xcrun notarytool submit "$submission" --keychain-profile "$profile" --wait 2>&1 | tee "$log"
set -e
if ! grep -q "status: Accepted" "$log"; then
  id=$(sed -n 's/^ *id: \([0-9a-f-]*\).*/\1/p' "$log" | head -1)
  echo "error: notarization wasn't accepted." >&2
  [[ -n "$id" ]] && echo "See why with: xcrun notarytool log $id --keychain-profile \"$profile\"" >&2
  exit 1
fi
rm -f "$submission"

echo "==> Stapling the ticket"
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=2 "$app"

ditto -c -k --keepParent "$app" "$dist/Photon-$version.zip"
# the tools on their own: the same signed binaries, covered by the app's notarization
# (Gatekeeper looks their ticket up online, since a bare executable can't carry a stapled one)
tools="$dist/photon-tools-$version"
mkdir -p "$tools"
ditto "$app/Contents/MacOS/photon-cli" "$tools/photon-cli"
ditto "$app/Contents/MacOS/photon-mcp" "$tools/photon-mcp"
ditto -c -k --keepParent "$tools" "$dist/photon-tools-$version.zip"
rm -rf "$tools"

echo
echo "Done:"
echo "  $dist/Photon-$version.zip"
echo "  $dist/photon-tools-$version.zip"
