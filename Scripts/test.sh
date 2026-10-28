#!/bin/sh
# Run the test suite. With only the Command Line Tools installed (no Xcode),
# SwiftPM does not find the Swift Testing framework on its own; point it there.
set -eu
CLT_DEV="/Library/Developer/CommandLineTools/Library/Developer"
if [ "$(xcode-select -p 2>/dev/null)" = "/Library/Developer/CommandLineTools" ] && [ -d "$CLT_DEV/Frameworks/Testing.framework" ]; then
  exec swift test \
    -Xswiftc -F -Xswiftc "$CLT_DEV/Frameworks" \
    -Xlinker -F -Xlinker "$CLT_DEV/Frameworks" \
    -Xlinker -rpath -Xlinker "$CLT_DEV/Frameworks" \
    -Xlinker -rpath -Xlinker "$CLT_DEV/usr/lib" "$@"
fi
exec swift test "$@"
