#!/bin/sh
set -eu

app=$1
pin="$HOME/Library/Application Support/TypeAloud/signing-identity"
identity=${SIGN_IDENTITY:-}
if [ -z "$identity" ] && [ -f "$pin" ]; then
    identity=$(cat "$pin")
    if ! printf '%s\n' "$identity" | grep -Eq '^[0-9a-fA-F]{40}$'; then
        echo "Invalid signing certificate fingerprint in $pin" >&2
        exit 1
    fi
fi

# Never retry a failed Keychain signature with an ad hoc one.
codesign --force --sign "${identity:--}" "$app"
codesign --verify --strict "$app"
