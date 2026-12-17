#!/bin/sh
set -eu

installed=$1
candidate=$2
codesign --verify --strict "$candidate"
[ -d "$installed" ] || exit 0

# An ad hoc build has no reusable identity. Allow its one-time replacement.
existing=$(codesign --display --verbose=2 "$installed" 2>&1)
if printf '%s\n' "$existing" | grep -qx 'Signature=adhoc'; then
    exit 0
fi

# Ask macOS to validate the update against the installed app's requirement.
# Checking the bundle identifier alone would also accept unrelated signers.
requirement=$(codesign --display -r- "$installed" | sed -n 's/^designated => //p')
if [ -z "$requirement" ] || ! codesign --verify --strict -R="$requirement" "$candidate"; then
    echo "Update stopped. Restore the original TypeAloud signing identity in Keychain." >&2
    exit 1
fi
