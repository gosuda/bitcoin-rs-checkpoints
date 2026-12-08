#!/usr/bin/env bash
# Uploads one bitcoin-rs state snapshot export to a draft GitHub Release and opens a pull request for its manifest.
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
usage: scripts/publish.sh <export-dir> [--blocks <stopped-datadir>/blocks] [--repo owner/name]

<export-dir> is the --out directory of bitcoin-rs-storage-convert snapshot-export.
The chunks and the block files become assets of the draft GitHub Release <network>-<height>-<hash>.
The manifest and the block checksums are committed on a new branch, and a pull request is opened.
The script never publishes the release and never pushes to the default branch.
EOF
  exit 2
}

[[ $# -ge 1 ]] || usage
export_dir=$1
shift
blocks_dir=""
repo=gosuda/bitcoin-rs-checkpoints
while [[ $# -gt 0 ]]; do
  case $1 in
    --blocks) blocks_dir=${2:?}; shift 2 ;;
    --repo) repo=${2:?}; shift 2 ;;
    *) usage ;;
  esac
done

for tool in git jq gh sha256sum; do
  command -v "$tool" >/dev/null || { echo "publish: $tool is required" >&2; exit 1; }
done

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
manifest=$export_dir/manifest.json
[[ -f $manifest ]] || { echo "publish: $manifest not found" >&2; exit 1; }
network=$(jq -er '.network' "$manifest")
height=$(jq -er '.anchor.height' "$manifest")
hash=$(jq -er '.anchor.hash' "$manifest")
key=$height-$hash
release=$network-$key
target=manifests/$network/$key.json
max_asset=$((1 << 31))
max_assets=1000

case $network in mainnet|testnet3|testnet4|signet|regtest) ;; *) echo "publish: unknown network $network" >&2; exit 1 ;; esac
[[ $key =~ ^[0-9]+-[0-9a-f]{64}$ ]] || { echo "publish: malformed anchor $key" >&2; exit 1; }

if [[ -n $blocks_dir && $network == mainnet ]]; then
  echo "publish: block files are published for regtest and test networks only" >&2
  exit 1
fi

if [[ -e $root/$target ]]; then
  echo "publish: $target already exists; published manifests never change" >&2
  exit 1
fi

default_branch=$(git -C "$root" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null || echo origin/main)
default_branch=${default_branch#origin/}

require_asset_size() {
  local size
  size=$(stat -c %s "$1")
  if (( size >= max_asset )); then
    echo "publish: $1 has $size bytes; every release asset must be under 2 GiB" >&2
    exit 1
  fi
}

chunk_files=()
while read -r name digest; do
  file=$export_dir/chunks/$name
  [[ -f $file ]] || { echo "publish: missing chunk $name" >&2; exit 1; }
  require_asset_size "$file"
  actual=$(sha256sum "$file" | cut -d' ' -f1)
  [[ $actual == "$digest" ]] || { echo "publish: chunk $name does not match the manifest" >&2; exit 1; }
  chunk_files+=("$file")
done < <(jq -r '.artifacts[] | .name as $n | .chunks | to_entries[] |
  "\($n).\(("0000" + (.key | tostring)) | .[-4:]) \(.value)"' "$manifest")

block_files=()
if [[ -n $blocks_dir ]]; then
  while IFS= read -r -d '' file; do
    require_asset_size "$file"
    block_files+=("$file")
  done < <(find "$blocks_dir" -maxdepth 1 -name 'blk*.dat' -type f -print0 | sort -z)
fi

assets=$(( ${#chunk_files[@]} + ${#block_files[@]} ))
if (( assets > max_assets )); then
  echo "publish: $assets release assets exceed the limit of $max_assets per release" >&2
  exit 1
fi

branch=checkpoint/$network-$height
if [[ $branch == "$default_branch" ]]; then
  echo "publish: refusing to publish on the default branch" >&2
  exit 1
fi
git -C "$root" switch -c "$branch"
mkdir -p "$root/manifests/$network"
cp -- "$manifest" "$root/$target"
git -C "$root" add -- "$target"
commit_paths=("$target")
if (( ${#block_files[@]} > 0 )); then
  mkdir -p "$root/blocks/$network/$key"
  (cd "$blocks_dir" && sha256sum blk*.dat) > "$root/blocks/$network/$key/SHA256SUMS"
  git -C "$root" add -- "blocks/$network/$key/SHA256SUMS"
  commit_paths+=("blocks/$network/$key/SHA256SUMS")
fi

gh release create "$release" --repo "$repo" --draft --title "$network $height" \
  --notes "State snapshot for $network at height $height ($hash)." -- "${chunk_files[@]}" "${block_files[@]}"
git -C "$root" commit --only -m "Add $network snapshot at height $height" -- "${commit_paths[@]}"

git -C "$root" push -u origin "$branch"
gh pr create --repo "$repo" --head "$branch" --base "$default_branch" \
  --title "Add $network snapshot at height $height" \
  --body "Manifest: \`$target\`. The chunks are assets of the draft release \`$release\`. Publish the release after this pull request merges; publishing creates its tag."

echo "manifest sha256 (publish it through a separate trusted channel):"
sha256sum "$root/$target"
