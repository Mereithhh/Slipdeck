#!/bin/bash
set -eu
# The VPN state does not tell us whether the target is reachable.
if [[ "$#" != 1 || ! "$1" =~ ^[[:alnum:]][[:alnum:]_.-]*$ ]]; then
    echo 'Usage: bash tools/availability.sh <ssh-alias>' >&2
    exit 2
fi
name=$1
if ssh -T -n -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=yes "$name" 'uname -sm;sw_vers -productVersion;swiftc --version' 2>/dev/null; then
    echo "$name ready"
else
    echo "$name unavailable"
    exit 1
fi
