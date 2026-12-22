#!/usr/bin/env bash
# Moves pin.json to PortSwigger's newest Stable desktop release. Needs curl, jq
# and nix. The hash is the checksum PortSwigger publishes, so nothing is
# downloaded here; building the package is what checks the jar against it.
set -euo pipefail

pin="$(dirname "${BASH_SOURCE[0]}")/pin.json"

release=$(curl -fsSL --retry 3 --max-time 60 https://portswigger.net/burp/releases/data | jq -r '
  [ .ResultSet.Results[]
    | select(.categories == ["Desktop"] and (.releaseChannels | index("Stable")))
    | .builds[]
    | select(.BuildCategoryPlatform == "Jar")
  ]
  | max_by(.Version | split(".") | map(tonumber))
  | "\(.Version) \(.Sha256Checksum)"')
read -r version sha256 <<< "$release"

# update-workstations.yml pushes the result straight to main, so nothing but a
# version and a checksum may come out of that response.
if ! [[ $version =~ ^[0-9]+(\.[0-9]+)+$ && $sha256 =~ ^[0-9a-f]{64}$ ]]; then
  echo "update.sh: no usable Stable desktop release in PortSwigger's data: $release" >&2
  exit 1
fi

current=$(jq -r .version "$pin")
if [ "$version" = "$current" ]; then
  echo "burpsuite $current is current"
  exit 0
fi
if [ "$(printf '%s\n%s\n' "$version" "$current" | sort -V | tail -n1)" = "$current" ]; then
  echo "update.sh: newest Stable is $version, older than the pinned $current" >&2
  exit 1
fi

hash=$(nix --extra-experimental-features nix-command hash convert --hash-algo sha256 --to sri "$sha256")
jq -n --arg version "$version" --arg hash "$hash" '{$version, $hash}' > "$pin"
echo "burpsuite $current -> $version"
