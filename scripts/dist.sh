#!/usr/bin/env bash
# Puts the web app and the plain pages together in dist/, which Firebase Hosting serves.
set -euo pipefail
cd "$(dirname "$0")/.."
(cd app && flutter build web --release --no-wasm-dry-run "$@")
rm -rf dist && mkdir dist
cp -r app/build/web/. dist/
cp -r hosting/. dist/
