# macOS may register a staged bundle when verification runs its embedded helper.
# Remove only the exact temporary path while it still exists.
unregister_build_copy() {
    local bundle="$1"
    local lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
    if [[ -d "$bundle" && -x "$lsregister" ]]; then
        "$lsregister" -u "$bundle" >/dev/null 2>&1 || true
    fi
}
