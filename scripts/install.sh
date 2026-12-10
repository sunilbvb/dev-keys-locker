#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INSTALL_BIN_DIR="${DKL_BIN_DIR:-$HOME/.local/bin}"
INSTALL_WEB_DIR="$HOME/.dev-keys-locker/web"

echo "==> Resolving Dart/Flutter workspace dependencies..."
(cd "$ROOT_DIR" && flutter pub get)

echo "==> Building Flutter Web dashboard..."
(cd "$ROOT_DIR/apps/dkl_web" && flutter build web --release)

echo "==> Compiling native dkl CLI binary..."
mkdir -p "$ROOT_DIR/bin"
dart compile exe "$ROOT_DIR/packages/dkl_cli/bin/dkl.dart" -o "$ROOT_DIR/bin/dkl"

echo "==> Installing to $INSTALL_BIN_DIR and $INSTALL_WEB_DIR..."
mkdir -p "$INSTALL_BIN_DIR" "$INSTALL_WEB_DIR"
cp "$ROOT_DIR/bin/dkl" "$INSTALL_BIN_DIR/dkl"
chmod +x "$INSTALL_BIN_DIR/dkl"
rm -rf "$INSTALL_WEB_DIR"
cp -R "$ROOT_DIR/apps/dkl_web/build/web" "$INSTALL_WEB_DIR"

echo ""
echo "Installed Dev Keys Locker!"
echo "  Binary: $INSTALL_BIN_DIR/dkl"
echo "  Web UI: $INSTALL_WEB_DIR"
if [[ ":$PATH:" != *":$INSTALL_BIN_DIR:"* ]]; then
  echo ""
  echo "Add $INSTALL_BIN_DIR to your PATH (e.g. in ~/.zshrc):"
  echo "  export PATH=\"$INSTALL_BIN_DIR:\$PATH\""
fi
