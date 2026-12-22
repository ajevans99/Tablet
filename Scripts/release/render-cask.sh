#!/bin/bash
# Renders the Homebrew cask for a release from Packaging/Homebrew/tablet.rb.template.
#
#   Scripts/release/render-cask.sh <version> <sha256 of Tablet-<version>.dmg> > tablet.rb
set -euo pipefail
# shellcheck source=Scripts/release/common.sh
. "$(dirname "$0")/common.sh"

[ $# -eq 2 ] || die "usage: Scripts/release/render-cask.sh <version> <sha256>"
version=$1
sha256=$2
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
    die "Version '$version' isn't MAJOR.MINOR.PATCH; Homebrew only gets full releases."
[[ $sha256 =~ ^[0-9a-f]{64}$ ]] || die "'$sha256' isn't a SHA-256 checksum."

# Drops the template's leading comment, which is about this repository, not the tap.
sed -e '1,/^cask /{/^#/d;}' -e "s/@VERSION@/$version/g" -e "s/@SHA256@/$sha256/g" \
    "$REPO_ROOT/Packaging/Homebrew/tablet.rb.template"
