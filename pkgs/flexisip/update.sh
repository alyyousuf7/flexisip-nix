#!/usr/bin/env nix-shell
#!nix-shell -i bash -p bash git jq nix
# Writes sources.json for a version of Flexisip, the newest stable one by
# default, with the submodule commits that version was released with.
#
# Usage: update.sh [version]
set -euo pipefail

file="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/sources.json"
gitlab=https://gitlab.linphone.org
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Reads only the file list of <rev> of a repository into $tmp/<name>.
clone() {
  local name=$1 url=$2 rev=$3
  git init -q --bare "$tmp/$name"
  git -C "$tmp/$name" fetch -q --depth 1 --filter=blob:none "$url" "$rev"
}

# The commit that a cloned repository has as the submodule at <path>.
submodule() { git -C "$tmp/$1" rev-parse --verify "FETCH_HEAD:$2"; }

hash() {
  # GitLab limits how fast it can be asked.
  for wait in 0 15 30 60; do
    sleep "$wait"
    if out=$(nix --extra-experimental-features nix-command store prefetch-file --json --unpack --name source "$1"); then
      jq -r .hash <<< "$out"
      return
    fi
  done
  return 1
}

source_json() {
  local name=$1 project=$2 rev=${3:?no commit found for $1} hash
  hash=$(hash "$gitlab/api/v4/projects/${project//\//%2F}/repository/archive.tar.gz?sha=$rev")
  jq -n --arg name "$name" --arg project "$project" --arg rev "$rev" --arg hash "$hash" \
    '{ ($name): { $project, $rev, $hash } }'
}

version=${1:-$(git ls-remote --tags --refs "$gitlab/BC/public/flexisip.git" |
  sed -nE 's|.*refs/tags/([0-9]+\.[0-9]+\.[0-9]+)$|\1|p' | sort -V | tail -n 1)}
if [[ $# -eq 0 && -e $file && $version == "$(jq -r .version "$file")" ]]; then
  echo "Flexisip $version is the newest"
  exit
fi

clone flexisip "$gitlab/BC/public/flexisip.git" "refs/tags/$version"
sdk=$(submodule flexisip linphone-sdk)
sdkVersion=$(git ls-remote --tags "$gitlab/BC/public/linphone-sdk.git" |
  sed -nE "s|^${sdk}[[:space:]]+refs/tags/([0-9]+\.[0-9]+\.[0-9]+)(\^\{\})?$|\1|p" | head -n 1)
[[ $sdkVersion ]] || { echo "linphone-sdk $sdk isn't a release" >&2; exit 1; }
clone linphone-sdk "$gitlab/BC/public/linphone-sdk.git" "$sdk"
mbedtls=$(submodule linphone-sdk external/mbedtls)
clone mbedtls "$gitlab/BC/public/external/mbedtls.git" "$mbedtls"
framework=$(submodule mbedtls framework)

{
  source_json flexisip BC/public/flexisip "$(git -C "$tmp/flexisip" rev-parse 'FETCH_HEAD^{commit}')"
  source_json sofia-sip BC/public/external/sofia-sip "$(submodule flexisip submodules/externals/sofia-sip)"
  source_json xsd BC/public/external/xsd "$(submodule flexisip submodules/externals/xsd)"
  source_json linphone-sdk BC/public/linphone-sdk "$sdk"
  source_json mbedtls BC/public/external/mbedtls "$mbedtls"
  for name in decaf soci srtp; do
    source_json "$name" "BC/public/external/$name" "$(submodule linphone-sdk "external/$name")"
  done
  frameworkHash=$(hash "https://github.com/Mbed-TLS/mbedtls-framework/archive/$framework.tar.gz")
  jq -n --arg rev "$framework" --arg hash "$frameworkHash" '{ "mbedtls-framework": { $rev, $hash } }'
} > "$tmp/sources"
jq -s --arg version "$version" --arg sdkVersion "$sdkVersion" \
  '{ $version, $sdkVersion, sources: add }' "$tmp/sources" > "$tmp/sources.json"
cp "$tmp/sources.json" "$file"
echo "Updated to Flexisip $version"
