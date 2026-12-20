#!/bin/bash
# Download the default release; the installer verifies publisher and Gatekeeper.
set -euo pipefail
ARCH="$(uname -m)"
case "$ARCH" in arm64|x86_64) ;; *) echo "Unsupported Mac architecture: $ARCH" >&2; exit 1 ;; esac
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/photoctl-download.XXXXXX")"
MOUNT="$STAGE/mounted"
mkdir "$MOUNT"
cleanup() {
    /usr/bin/hdiutil detach "$MOUNT" -quiet >/dev/null 2>&1 || true
    rm -rf -- "$STAGE"
}
trap 'download_status=$?; cleanup; exit "$download_status"' EXIT
# Closing the Terminal window. With a trap, bash waits for the installer first.
trap 'exit 1' HUP TERM
URL="https://github.com/viticci/photoctl/releases/latest/download/PhotoCTL-$ARCH.dmg"
echo "Downloading the signed PhotoCTL release for ${ARCH}..."
if ! /usr/bin/curl --fail --location --silent --show-error --proto '=https' --tlsv1.2 "$URL" -o "$STAGE/PhotoCTL.dmg"; then
    echo "No downloadable release was available. To build this checkout for free, run ./install.sh --from-source." >&2
    exit 1
fi
/usr/bin/hdiutil attach "$STAGE/PhotoCTL.dmg" -readonly -nobrowse -mountpoint "$MOUNT" -quiet
APP="$MOUNT/PhotoCTL Capability Host.app"
# Run the release's own installer, so an older checkout can safely install a
# newer release. Verify the bundle before trusting its shell script.
REQUIREMENT='=identifier "net.macstories.photoctl.capability-host" and anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "4W35M4UN6R"'
/usr/bin/codesign --verify --deep --strict -R "$REQUIREMENT" "$APP"
/usr/sbin/spctl --assess --type execute "$APP"
/bin/bash "$APP/Contents/Resources/Distribution/install.sh" --prebuilt "$APP" "$@"
