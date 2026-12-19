#!/bin/bash
# Fetch and unpack the pinned python-build-standalone CPython (arm64) plus a
# standalone uv binary (used at first run to update yt-dlp in the writable
# layer). Idempotent: skips anything already staged.
source "$(dirname "$0")/config.sh"

mkdir -p "$RUNTIME_DIR"

if [[ -x "$PYTHON_BIN" ]]; then
    echo "python runtime already staged: $("$PYTHON_BIN" --version)"
else
    echo "fetching $PBS_ASSET"
    curl -fsSL "$PBS_URL" -o "$RUNTIME_DIR/$PBS_ASSET"
    echo "$PBS_SHA256  $RUNTIME_DIR/$PBS_ASSET" | shasum -a 256 -c -
    tar -xzf "$RUNTIME_DIR/$PBS_ASSET" -C "$RUNTIME_DIR"
    rm "$RUNTIME_DIR/$PBS_ASSET"
    [[ -x "$PYTHON_BIN" ]] || { echo "ERROR: $PYTHON_BIN missing after unpack" >&2; exit 1; }
    echo "staged $("$PYTHON_BIN" --version)"
fi

if [[ -x "$RUNTIME_DIR/uv" ]]; then
    echo "uv already staged: $("$RUNTIME_DIR/uv" --version)"
else
    echo "fetching uv (aarch64-apple-darwin)"
    UV_ASSET="uv-aarch64-apple-darwin.tar.gz"
    curl -fsSL "https://github.com/astral-sh/uv/releases/download/${UV_VERSION}/${UV_ASSET}" \
        -o "$RUNTIME_DIR/$UV_ASSET"
    echo "$UV_SHA256  $RUNTIME_DIR/$UV_ASSET" | shasum -a 256 -c -
    tar -xzf "$RUNTIME_DIR/$UV_ASSET" -C "$RUNTIME_DIR" --strip-components=1 uv-aarch64-apple-darwin/uv
    rm "$RUNTIME_DIR/$UV_ASSET"
    echo "staged uv $("$RUNTIME_DIR/uv" --version)"
fi
