#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DYLD_FRAMEWORK_PATH="/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
export DYLD_LIBRARY_PATH="/Library/Developer/CommandLineTools/Library/Developer/usr/lib"
test_args=(-Xswiftc -F -Xswiftc "$DYLD_FRAMEWORK_PATH")
if [[ $# -gt 0 ]]; then
    exec swift test "${test_args[@]}" "$@"
fi

# AppKit window layout runs on the main actor. Run UI tests in their own process
# so layout cannot stall the daemon tests' simulated trial and cancellation deadlines.
swift test "${test_args[@]}" --skip ThinkBookControlAppTests
exec swift test "${test_args[@]}" --filter ThinkBookControlAppTests
