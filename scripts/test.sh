#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
PROJECT_DIR="${SCRIPT_DIR:h}"

cd "$PROJECT_DIR"
zsh "$SCRIPT_DIR/test-deep-links.sh"
swift build
swift run FocusStudioPermissionTests
swift run FocusStudioE2E --output-dir "$PROJECT_DIR/.artifacts/e2e"
swift "$SCRIPT_DIR/test-localization.swift"
zsh "$SCRIPT_DIR/test-language-preferences.sh" --skip-build
zsh "$SCRIPT_DIR/test-app-regression.sh" --skip-build
zsh "$SCRIPT_DIR/test-toolbar-snapshots.sh" --skip-build
zsh "$SCRIPT_DIR/test-installation.sh"
zsh "$SCRIPT_DIR/test-installation-handoff.sh"
bash "$SCRIPT_DIR/test-updates.sh"
bash "$SCRIPT_DIR/test-update-restart.sh"
zsh "$SCRIPT_DIR/test-update-installer.sh"
zsh "$SCRIPT_DIR/test-codex-plan-runner.sh" --skip-build
bash "$SCRIPT_DIR/test-codex-connection.sh" --skip-build
bash "$SCRIPT_DIR/test-ai-gateway.sh"
zsh "$SCRIPT_DIR/test-ai-assistant.sh" --skip-build
zsh "$SCRIPT_DIR/test-mcp.sh" --skip-build
