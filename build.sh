#!/bin/bash
# Build the native macOS app from any working directory.
set -euo pipefail
PROJECT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
exec "$PROJECT_DIR/macOS/build.sh" "$@"
