#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
test_dir=$(mktemp -d -t focus-update-installer)
trap 'rm -f "$test_dir/installer-tests"; rmdir "$test_dir"' EXIT
swiftc -parse-as-library Sources/FocusStudio/AppInstallation.swift Sources/FocusStudio/AppUpdateInstaller.swift \
    Tests/FocusStudioUpdateInstallerTests/main.swift -o "$test_dir/installer-tests"
"$test_dir/installer-tests"
python3 - "$test_dir/installer-tests" <<'PY'
import os, subprocess, sys

ready_read, ready_write = os.pipe()
result_read, result_write = os.pipe()
parent = os.fork()
if parent == 0:
    os.close(result_read)
    subprocess.Popen([sys.argv[1], "--wait-for-parent", str(ready_write)],
                     pass_fds=(ready_write,), stdout=result_write)
    os.close(ready_write)
    os._exit(0 if os.read(ready_read, 1) == b"\x01" else 1)
os.close(ready_read)
os.close(ready_write)
os.close(result_write)
with os.fdopen(result_read, "rb") as result:
    observed = result.read()
_, status = os.waitpid(parent, 0)
assert status == 0 and b"Parent exit detected" in observed, observed
print(observed.decode().strip())
PY
