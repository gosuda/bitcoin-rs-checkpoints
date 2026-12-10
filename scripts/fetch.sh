#!/usr/bin/env bash
# Downloads one bitcoin-rs state snapshot and checks it against a trusted manifest digest.
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
usage: scripts/fetch.sh <network> <height>-<hash> <dest> --trust-manifest-sha256 <hex>
                        [--mirror <https:// or file:// URL of a copy of this repository's tree>]
                        [--ref <commit>] [--repo owner/name] [--jobs N] [--with-blocks]

Default (release): the manifest and the block checksums come from the repository at --ref. The
chunks and the block files are assets of the GitHub Release <network>-<height>-<hash>.
--mirror: every file comes from the same path below the URL as in this repository's tree.
EOF
  exit 2
}

[[ $# -ge 3 ]] || usage
network=$1
key=$2
dest=$3
shift 3
ref=""
repo=gosuda/bitcoin-rs-checkpoints
jobs=4
with_blocks=0
mirror=""
trust=""
while [[ $# -gt 0 ]]; do
  case $1 in
    --trust-manifest-sha256) trust=${2:?}; shift 2 ;;
    --ref) ref=${2:?}; shift 2 ;;
    --repo) repo=${2:?}; shift 2 ;;
    --jobs) jobs=${2:?}; shift 2 ;;
    --with-blocks) with_blocks=1; shift ;;
    --mirror) mirror=${2:?}; shift 2 ;;
    *) usage ;;
  esac
done
case $network in mainnet|testnet3|testnet4|signet|regtest) ;; *) usage ;; esac
[[ $key =~ ^[0-9]+-[0-9a-f]{64}$ ]] || usage
[[ $jobs =~ ^[1-9][0-9]*$ ]] || usage
trust=${trust,,}
if ! [[ $trust =~ ^[0-9a-f]{64}$ ]]; then
  echo "fetch: --trust-manifest-sha256 <64 hex characters> is required; take it from a channel you trust" >&2
  exit 2
fi
[[ $repo =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || usage
[[ -z $mirror || $mirror =~ ^(https|file):// ]] || usage
mirror=${mirror%/}

for tool in curl jq sha256sum git xargs; do
  command -v "$tool" >/dev/null || { echo "fetch: $tool is required" >&2; exit 1; }
done

max_manifest=$((1 << 20))
max_sums=$((1 << 20))
max_block_file=$((1 << 31))
max_chunks=1000
if [[ -n $mirror ]]; then
  protocols='=https,file'
else
  protocols='=https'
fi
fetch_file() {
  local url=$1 out=$2 limit=$3
  curl -fsSL --retry 5 --proto "$protocols" --proto-redir '=https' \
    --max-filesize "$limit" -o "$out" "$url"
  if (( $(stat -c %s "$out") > limit )); then
    rm -f -- "$out"
    echo "fetch: $url is larger than its size limit" >&2
    return 1
  fi
}

started=$(date +%s)
if [[ -n $mirror ]]; then
  raw=$mirror
  chunk_base=$mirror/chunks/$network/$key
  block_base=$mirror/blocks/$network/$key
else
  if [[ -z $ref ]]; then
    ref=$(git ls-remote "https://github.com/$repo" refs/heads/main | cut -f1)
    [[ -n $ref ]] || { echo "fetch: cannot resolve main of $repo" >&2; exit 1; }
  fi
  [[ $ref =~ ^[0-9a-f]{40}$ ]] || { echo "fetch: --ref must be a full commit id" >&2; exit 2; }
  echo "fetch: using $repo at commit $ref"
  raw=https://raw.githubusercontent.com/$repo/$ref
  chunk_base=https://github.com/$repo/releases/download/$network-$key
  block_base=$chunk_base
fi

mkdir -p "$dest/chunks"
manifest=$dest/manifest.json
fetch_file "$raw/manifests/$network/$key.json" "$manifest.part" "$max_manifest"
if [[ $(sha256sum "$manifest.part" | cut -d' ' -f1) != "$trust" ]]; then
  rm -f -- "$manifest.part"
  echo "fetch: the manifest does not match --trust-manifest-sha256; nothing else was downloaded" >&2
  exit 1
fi
mv -- "$manifest.part" "$manifest"

chunk_bytes=$(jq -er '.chunk_bytes' "$manifest")
if ! [[ $chunk_bytes =~ ^[1-9][0-9]*$ ]] || (( chunk_bytes >= max_block_file )); then
  echo "fetch: the manifest has an invalid chunk size" >&2
  exit 1
fi

# Downloads one file up to a size limit, resumes a partial .part file, and keeps it only when its SHA-256 matches.
download() {
  local url=$1 final=$2 digest=$3 limit=$4
  if [[ -f $final ]] && [[ $(sha256sum "$final" | cut -d' ' -f1) == "$digest" ]]; then
    return 0
  fi
  local options=(-fL --retry 5 --retry-delay 2 -s -S --proto "$protocols" --proto-redir '=https'
    --max-filesize "$limit")
  if ! curl "${options[@]}" -C - -o "$final.part" "$url"; then
    rm -f -- "$final.part"
    curl "${options[@]}" -o "$final.part" "$url"
  fi
  if (( $(stat -c %s "$final.part") > limit )) ||
    [[ $(sha256sum "$final.part" | cut -d' ' -f1) != "$digest" ]]; then
    rm -f -- "$final.part"
    echo "fetch: $final does not match its expected size or SHA-256" >&2
    return 1
  fi
  mv -- "$final.part" "$final"
}
export -f download
export protocols

if ! jq -e --argjson max "$max_chunks" '
    all(.artifacts[]; (.name | test("^(headers|utxo|undo|scripthistory-v1)\\.dat$")) and
      all(.chunks[]; test("^[0-9a-f]{64}$"))) and
    (([.artifacts[].chunks | length] | add // 0) <= $max)' "$manifest" >/dev/null; then
  echo "fetch: the manifest names an unexpected chunk" >&2
  exit 1
fi
jobs_list=()
while read -r artifact index digest; do
  name=$(printf '%s.%04d' "$artifact" "$((10#$index))")
  jobs_list+=("$chunk_base/$name" "$dest/chunks/$name" "$digest" "$chunk_bytes")
done < <(jq -r '.artifacts[] | .name as $n | .chunks | to_entries[] | "\($n) \(.key) \(.value)"' \
  "$manifest")
printf '%s\n' "${jobs_list[@]}" | xargs -r -d '\n' -n 4 -P "$jobs" bash -c 'download "$@"' _

if (( with_blocks )); then
  mkdir -p "$dest/blocks"
  fetch_file "$raw/blocks/$network/$key/SHA256SUMS" "$dest/blocks/SHA256SUMS" "$max_sums"
  block_jobs=()
  while read -r digest name; do
    if ! [[ $name =~ ^blk[0-9]{5}\.dat$ && $digest =~ ^[0-9a-f]{64}$ ]]; then
      echo "fetch: SHA256SUMS names an unexpected block file" >&2
      exit 1
    fi
    block_jobs+=("$block_base/$name" "$dest/blocks/$name" "$digest" "$max_block_file")
  done < "$dest/blocks/SHA256SUMS"
  printf '%s\n' "${block_jobs[@]}" | xargs -r -d '\n' -n 4 -P "$jobs" bash -c 'download "$@"' _
fi

echo "fetch: finished in $(( $(date +%s) - started )) s"
cat <<EOF
Next step:

bitcoin-rs-storage-convert snapshot-import --network $network \\
  --manifest $manifest --chunks $dest/chunks \\
  --blocks <bitcoin-rs blocks directory> --to <new datadir> \\
  --trust-manifest-sha256 $trust
EOF
