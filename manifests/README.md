# Manifests

Each file is `<network>/<height>-<hash>.json`: the exact bytes that `bitcoin-rs-storage-convert snapshot-export` wrote. The importer refuses a manifest whose bytes are not in canonical form, so do not reformat or edit these files.

A published manifest never changes. A new snapshot gets a new file.

The SHA-256 of a manifest file is the value an operator trusts. This directory does not hold those values on purpose: a value from the same place as the files proves nothing. Get it from a bitcoin-rs release or from a channel you trust.

The `regtest` example was written by the real export tool from a regtest test chain at height 200 with P2SH, P2WSH and P2WPKH spends and full indexes.
