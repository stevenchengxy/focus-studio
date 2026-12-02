#!/bin/zsh
# Coverage for focus-studio-mcp, the stdio MCP server:
# 1. Tests/MCPTests/*.swift: the v1 catalog (exact names, conservative
#    schemas), the SDK adapter's tools/list entries and result mapping by
#    protocol version, JSON values, identity, the progress relay, and the
#    server over a scripted transport (handshake, forwarding with working
#    directory/client/version/roots, progress, cancellation, unknown and
#    withheld tools, shutdown), and the helper's end of the control channel
#    (SocketAppForwarder) against an in-process fake app on a real Unix
#    socket and a scripted launcher (hello, calls, progress, the app quitting
#    mid-call, reconnecting, protocol mismatch, opening the app, cancellation,
#    shutdown). Compiled from the helper's sources (not its main.swift) and
#    linked with the objects of the helper's debug build.
# 2. Tests/MCPTests/mcp_client.py: the built helper over real stdio, as a
#    stdlib-only Python MCP client (version negotiation, ping, tools/list
#    against the catalog, tools/call, -32602, unknown arguments, batches
#    -32600, progress token, cancellation, an idle helper that does not poll
#    and leaves stdin blocking, stdout carrying only JSON-RPC, exit at end of
#    input), the helper against Tests/MCPTests/fake-app.py on a socket of its
#    own (forwarding, progress, cancel, quit mid-call, crash, reconnect,
#    protocol mismatch, late hello, shutdown; launch settings refused before
#    anything opens), then the same handshake from inside a minimal
#    Focus Studio.app and through a symlink to it, which must report the
#    app's version. No run opens or reaches a real Focus Studio: every helper
#    gets FOCUS_STUDIO_MCP_NO_LAUNCH=1 and a scratch FOCUS_STUDIO_CONTROL_SOCKET.
# The end-to-end run against the real ControlServer is in
# scripts/test-app-regression.sh (MCPEndToEndRegression + mcp_e2e.py).
set -euo pipefail
SCRIPT_DIR="${0:A:h}"
PROJECT_DIR="${SCRIPT_DIR:h}"
cd "$PROJECT_DIR"
if [[ "${1:-}" != "--skip-build" ]]; then
    swift build --product focus-studio-mcp
fi
BUILD_DIR="$(swift build --show-bin-path)"
HELPER="$BUILD_DIR/focus-studio-mcp"
LINK_LIST="$BUILD_DIR/focus-studio-mcp.product/Objects.LinkFileList"
[[ -x "$HELPER" && -f "$LINK_LIST" ]] || { echo "Build focus-studio-mcp first: swift build --product focus-studio-mcp" >&2; exit 1; }
TEST_DIR="$PROJECT_DIR/.artifacts/mcp-tests"
mkdir -p "$TEST_DIR"

HELPER_SOURCES=(Sources/FocusStudioMCP/*.swift)
HELPER_SOURCES=("${(@)HELPER_SOURCES:#Sources/FocusStudioMCP/main.swift}")
# Everything the helper links except its own objects: Core, Automation, the
# MCP SDK and the SDK's dependencies, whatever they are in this SDK version.
DEPENDENCY_OBJECTS=("${(@f)$(grep -v '/FocusStudioMCP\.build/' "$LINK_LIST")}")
swiftc -parse-as-library -g \
  -target "$(uname -m)-apple-macosx15.0" \
  -I "$BUILD_DIR/Modules" \
  "${HELPER_SOURCES[@]}" \
  Tests/MCPTests/*.swift \
  "${DEPENDENCY_OBJECTS[@]}" \
  -o "$TEST_DIR/MCPTests"
"$TEST_DIR/MCPTests" --fixture "$PROJECT_DIR/Tests/MCPTests/v1-tools.txt" --dump "$TEST_DIR/catalog.json"

python3 "$PROJECT_DIR/Tests/MCPTests/mcp_client.py" "$HELPER" \
  --catalog "$TEST_DIR/catalog.json" \
  --fixture "$PROJECT_DIR/Tests/MCPTests/v1-tools.txt" \
  --expect-version 0.0.0-dev

# From Focus Studio.app/Contents/MacOS the helper reports the app's version,
# whatever the executable's name, and also when started through a symlink
# (a PATH shortcut, a Homebrew cask binary), which Bundle.main does not follow.
source "$SCRIPT_DIR/build-registration.zsh"
PROBE_DIR="$(mktemp -d -t focus-studio-mcp-probe)"
BUNDLE_PROBE="$PROBE_DIR/Focus Studio.app"
cleanup_bundle_probe() {
    unregister_build_copy "$BUNDLE_PROBE"
    rm -rf -- "$PROBE_DIR"
}
trap cleanup_bundle_probe EXIT
APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PROJECT_DIR/Resources/Info.plist")"
mkdir -p "$BUNDLE_PROBE/Contents/MacOS" "$PROBE_DIR/bin"
cp "$PROJECT_DIR/Resources/Info.plist" "$BUNDLE_PROBE/Contents/Info.plist"
cp "$HELPER" "$BUNDLE_PROBE/Contents/MacOS/focus-studio-mcp"
ln -s "$BUNDLE_PROBE/Contents/MacOS/focus-studio-mcp" "$PROBE_DIR/bin/focus-studio-mcp"
for probe in "$BUNDLE_PROBE/Contents/MacOS/focus-studio-mcp" "$PROBE_DIR/bin/focus-studio-mcp"; do
    python3 "$PROJECT_DIR/Tests/MCPTests/mcp_client.py" "$probe" \
      --catalog "$TEST_DIR/catalog.json" \
      --fixture "$PROJECT_DIR/Tests/MCPTests/v1-tools.txt" \
      --expect-version "$APP_VERSION" \
      --handshake-only
done
