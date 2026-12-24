#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
python3 -B "$SCRIPT_DIR/install_menu_test.py" "$SCRIPT_DIR/../.."
