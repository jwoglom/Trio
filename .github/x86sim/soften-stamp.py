#!/usr/bin/env python3
"""Test-only, for the x86sim run: TandemKit's "Stamp Git Commit" phase ends with a PlistBuddy Add whose failure
stops the build. Keep the step but report a failure (with whether the Info.plist exists) instead of failing."""
import sys
old = r'/usr/libexec/PlistBuddy -c \"Add :TandemKitGitCommit string $commit\" \"$plist\"\n";'
new = (r'/usr/libexec/PlistBuddy -c \"Add :TandemKitGitCommit string $commit\" \"$plist\" || echo \"x86sim-stamp: PlistBuddy Add failed'
       r' for $plist (exists: $(test -f \"$plist\" && echo yes || echo no); head: $(head -c 8 \"$plist\" 2>&1 | od -c | head -1))\" >&2\n";')
for p in sys.argv[1:]:
    s = open(p, encoding="utf-8").read()
    if old in s:
        open(p, "w", encoding="utf-8").write(s.replace(old, new))
        print(f"{p}: Stamp Git Commit reports instead of failing")
