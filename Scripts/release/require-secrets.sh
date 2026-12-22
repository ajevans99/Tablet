#!/bin/bash
# Fails, naming every missing one, unless each of the named secrets is set and non-empty in the
# environment. The workflows run it first so a setup mistake shows up before a long build.
#
#   Scripts/release/require-secrets.sh <environment> <NAME>...
#
# <environment> is the GitHub environment that should hold them, for the message.
set -euo pipefail
# shellcheck source=Scripts/release/common.sh
. "$(dirname "$0")/common.sh"

[ $# -ge 2 ] || die "usage: Scripts/release/require-secrets.sh <environment> <NAME>..."
environment=$1
shift

missing=()
for name in "$@"; do
    [ -n "$(printenv "$name" || true)" ] || missing+=("$name")
done

if [ ${#missing[@]} -gt 0 ]; then
    die "Missing secrets: ${missing[*]}. Add them to the \"$environment\" environment (Settings > Environments > $environment); see docs/release.md."
fi
echo "All the required secrets are set."
