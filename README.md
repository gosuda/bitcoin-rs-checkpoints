# bitcoin-rs checkpoints

This repository holds state snapshots for [bitcoin-rs](https://github.com/gosuda/bitcoin-rs). A state snapshot lets you start a bitcoin-rs node with a full UTXO set and full indexes at one block, without replaying the whole chain. The import builds the transaction index from the block bodies; the script history index comes from the snapshot.

Large snapshot files are GitHub Release assets. This repository keeps the manifests, the block checksums and the scripts in plain Git, and one small regtest example with its chunk files.

## Read this first: what you trust

A downloaded snapshot is **trusted state**. The import tool checks that the files are complete and match the manifest you trust, and it checks every block body against the block headers. It cannot check that the UTXO set or the indexes are correct. If you need to check everything yourself, sync the node from genesis instead (initial block download).

Nothing in this repository is a trust root. The trusted value is the SHA-256 of a manifest file. You get that value from a channel you already trust: a bitcoin-rs release that has it built in, or the publisher's announcement on a channel you choose. Never compute it from the files you downloaded from here.

## Layout

| Path | Content |
|---|---|
| `manifests/<network>/<height>-<hash>.json` | The exact manifest bytes. Plain Git. Never changed after publication. |
| `blocks/<network>/<height>-<hash>/SHA256SUMS` | Download checks for the block files. Plain Git. The import checks the blocks against the headers anyway. |
| Release `<network>-<height>-<hash>` | The assets: the snapshot chunks `<artifact>.<NNNN>`, 1 GiB or less each, and optional block files `blkNNNNN.dat` of the exporting node (regtest and test networks only). |
| `chunks/<network>/<height>-<hash>/<artifact>.<NNNN>` and `blocks/<network>/<height>-<hash>/blkNNNNN.dat` | The same chunks and block files as plain Git files. Only the regtest example has them (about 180 KB). |
| `scripts/fetch.sh` | Downloads one snapshot and checks every chunk. |
| `scripts/publish.sh` | Uploads one snapshot to a draft release and opens a pull request for its manifest. |

The manifest names chunks only by artifact name and number, so the same manifest works for every way of getting the chunks: GitHub Release assets or a mirror. A mirror is a copy of the `manifests/`, `chunks/` and `blocks/` trees of this repository behind one `https://` or `file://` URL.

## Get a snapshot

```sh
scripts/fetch.sh <network> <height>-<hash> /srv/snapshot \
  --trust-manifest-sha256 <value from your trusted channel>
```

- `--trust-manifest-sha256` is required. The script downloads only the manifest first and stops unless its SHA-256 equals this value. It reads the chunk list only from a manifest that matched. It accepts only the known artifact names and at most 1000 chunks.
- The script downloads the manifest and the block checksums from this repository, and the chunks and block files from the GitHub Release `<network>-<height>-<hash>`. `--ref <commit>` pins the repository commit. Without it, the script uses the current `main` commit and prints it.
- `--mirror <url>` downloads every file from a mirror instead of the release, for example `--mirror file:///mnt/checkpoints`. The URL must use `https://` or `file://`. `--ref` does not apply to a mirror.
- `--with-blocks` also downloads the block files of a regtest or test-network snapshot.
- `--jobs N` sets the number of parallel downloads (default 4).
- An interrupted run continues where it stopped. A chunk that already matches is skipped. A partial chunk resumes.
- Every chunk is kept only when its SHA-256 matches the manifest. A download stops at the chunk size of the manifest (1 MiB for the manifest and `SHA256SUMS`, 2 GiB for a block file).

The regtest example is not a release. Fetch it from the file tree of one commit of this repository. Replace `<commit>` with a full commit id:

```sh
scripts/fetch.sh regtest 200-37b862b287fb1910348fb8bce660beebaad9b1531a426bd99046ba12a31ce02b /srv/snapshot --with-blocks \
  --trust-manifest-sha256 <value from your trusted channel> \
  --mirror https://raw.githubusercontent.com/gosuda/bitcoin-rs-checkpoints/<commit>
```

## Import

You need the block bodies from genesis to the snapshot block: the `blocks/` directory of a stopped bitcoin-rs node of the same storage version, or the block files of a regtest or test-network snapshot (`--with-blocks`).

```sh
bitcoin-rs-storage-convert snapshot-import --network regtest \
  --manifest /srv/snapshot/manifest.json --chunks /srv/snapshot/chunks \
  --blocks /srv/snapshot/blocks --to /srv/new-node \
  --trust-manifest-sha256 <value from your trusted channel>
```

The destination must not exist. The tool builds the data directory next to it and renames it into place only when every check passed. If it fails, it removes its work and prints a JSON line that names the failed check.

## First start

Start the node on the new directory with the indexes that the snapshot covers, for example `--txindex=true --scriptindex=full`. The node starts at the snapshot block and catches up from peers. It logs a warning that the state is not script-validated. That is correct: you trusted the snapshot.

To check everything locally, start once with `--validation-mode full`. The node replays all blocks from genesis. Then stop it and run `bitcoin-rs-storage-convert rebuild-index --datadir <dir>` so the indexes are rebuilt from the checked blocks too.

## Publish a snapshot (maintainers)

1. Stop a fully synced node cleanly and run `bitcoin-rs-storage-convert snapshot-export --datadir <dir> --network <net> --out <export-dir>`.
2. Run `scripts/publish.sh <export-dir> [--blocks <dir>/blocks]`. It needs `gh` with write access to the repository.
3. The script refuses an existing manifest, any file of 2 GiB or more, block files for mainnet, and more than 1000 release assets. It creates the draft release `<network>-<height>-<hash>` and uploads the chunks and the block files to it. Then it commits the manifest and the block checksums on a new `checkpoint/<network>-<height>` branch, pushes the branch and opens a pull request. It never pushes to the default branch and never publishes the release.
4. Publish the draft release by hand, only after the pull request merges. Publishing creates the release tag.
5. Publish the printed manifest SHA-256 through a separate channel. A built-in value needs a bitcoin-rs pull request.

## Storage and download quotas

The chunks and the block files of a snapshot are GitHub Release assets, except those of the regtest example. GitHub documents these limits in [About releases](https://docs.github.com/en/repositories/releasing-projects-on-github/about-releases): each asset must be under 2 GiB, a release can have up to 1000 assets, and there is no limit on the total size of a release or on bandwidth. A manifest lists at most 1000 chunks of 1 GiB or less each, so the chunks of one snapshot fit in one release. Check the current GitHub limits before you publish.

Git LFS is not used. Its storage and download bandwidth are metered, and when a quota runs out, LFS downloads stop for everyone.
