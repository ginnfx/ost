# Shared packaging configuration. Sourced by every numbered script.
set -euo pipefail

PACKAGING_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "$PACKAGING_DIR")"
RUNTIME_DIR="$PACKAGING_DIR/runtime"           # staging area, gitignored
PYTHON_DIR="$RUNTIME_DIR/python"               # unpacked python-build-standalone
PYTHON_BIN="$PYTHON_DIR/bin/python3.11"

# Pinned toolchain. Bump deliberately, never implicitly: take each SHA-256 from
# the upstream release page when you change a version.
PBS_TAG="20260623"
UV_VERSION="0.13.15"
UV_SHA256="fd5de59c5e2bb987ee79ecfc4176973a0ad0befa8a8833e2dbf09a17678a6c21"

# Build architecture -> python-build-standalone triplet. macOS scripts default
# to Apple Silicon; set OST_ARCH=x86_64 for an Intel build. The Windows/Linux
# clients use their own scripts (clients/*/packaging) with win/linux triplets.
OST_ARCH="${OST_ARCH:-aarch64}"
case "$OST_ARCH" in
  aarch64) PBS_TRIPLET="aarch64-apple-darwin"
           PBS_SHA256="d2324bfd1a7b9fc44ccd884c3a2505bcab6691dbfd4f8270e10c50aaa4e19506" ;;
  x86_64)  PBS_TRIPLET="x86_64-apple-darwin"
           PBS_SHA256="38f3c18a4ccbd6faa09243c45c85d8e09b5a7b345e02f174346cf72ebf901f87" ;;
  *) echo "unknown OST_ARCH: $OST_ARCH" >&2; exit 1 ;;
esac
PBS_ASSET="cpython-3.11.15+${PBS_TAG}-${PBS_TRIPLET}-install_only.tar.gz"
PBS_URL="https://github.com/astral-sh/python-build-standalone/releases/download/${PBS_TAG}/${PBS_ASSET}"

# Backend deps bundled into the signed runtime, pinned by version and hash.
# Regenerate with the command at the top of the file. yt-dlp is ALSO bundled as
# a fallback, but the live copy lives in the user-writable layer (see api.py
# sys.path bootstrap) so it can be upgraded without re-signing.
REQUIREMENTS_LOCK="$PACKAGING_DIR/requirements.lock"

# Signing. Override with a real identity for release:
#   CODESIGN_IDENTITY="Developer ID Application: Name (TEAMID)" ./05_codesign.sh <app>
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"    # "-" = ad-hoc (local dev verification)
ENTITLEMENTS="$PACKAGING_DIR/entitlements.plist"
NOTARY_PROFILE="${NOTARY_PROFILE:-ost-notary}" # xcrun notarytool store-credentials ost-notary
