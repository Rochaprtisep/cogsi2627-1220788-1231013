#!/usr/bin/env bash
# app VM: builds the Bookstore from the repository's CA6/bookstore folder (runs as the vagrant user). Idempotent.
# The CA6 folder is mounted at /ca6 by the Vagrantfile, so the build uses the local files:
# no push to GitHub is needed before testing a change.
set -euo pipefail

BUILD_APPS="${BUILD_APPS:-true}"
SRC_DIR=/ca6/bookstore
BUILD_DIR="$HOME/bookstore"

if [ "$BUILD_APPS" != "true" ]; then
  echo "[app-build] BUILD_APPS=false - build ignorado"
  exit 0
fi

if [ ! -f "$SRC_DIR/settings.gradle" ]; then
  echo "[app-build] ERRO: $SRC_DIR nao existe. A pasta CA6 esta montada em /ca6?" >&2
  exit 1
fi

# Build on the VM's own disk, not on the shared folder (faster, and the host's build/ and .gradle/ are left alone)
echo "[app-build] A copiar $SRC_DIR para $BUILD_DIR"
rsync -a --delete --exclude build/ --exclude .gradle/ --exclude app/build/ "$SRC_DIR/" "$BUILD_DIR/"

# The working copy may come from Windows: the wrapper script must have Unix line endings
sed -i 's/\r$//' "$BUILD_DIR/gradlew"

echo "[app-build] Build do Bookstore"
# Tests already run on the developer's machine; here only the artifact is needed
(cd "$BUILD_DIR" && bash gradlew clean bootJar --no-daemon --console=plain)
