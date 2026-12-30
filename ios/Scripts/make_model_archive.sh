#!/usr/bin/env bash
# Packs a compiled Core ML model directory (e.g. depthpro2-h_t2_w8.mlmodelc) into the
# single-file form SOLBE can import (DepthModelStore + ModelArchive):
#
#   <out>/<name>.aar   one Apple Archive file (LZFSE, lossless)
#
# The archive contains the *contents* of the .mlmodelc (no top-level folder). It is verified by
# extracting it again with `aa` and comparing every file byte-for-byte (diff -r) against the source.
#
# Usage: Scripts/make_model_archive.sh <model.mlmodelc | folder> <output-dir>
set -euo pipefail

SRC="${1:?usage: make_model_archive.sh <model.mlmodelc> <output-dir>}"
OUT="${2:?usage: make_model_archive.sh <model.mlmodelc> <output-dir>}"
SRC="${SRC%/}"
NAME="$(basename "$SRC" .mlmodelc)"
mkdir -p "$OUT"
AAR="$OUT/$NAME.aar"

echo "==> Archiving $SRC -> $AAR"
# Owner / flags / timestamps / xattrs are left out: only paths, modes, mtimes and data matter.
# SH2 (per-file SHA-256) is added: `aa extract` does not check it, but the app re-hashes every
# extracted file against it, because LZFSE does not detect corrupted payload bytes by itself.
aa archive -d "$SRC" -o "$AAR" -a lzfse -b 4m -exclude-field uid,gid,flg,btm,ctm,xat,acl -include-field sh2

echo "==> Verifying round trip"
CHECK="$(mktemp -d "${TMPDIR:-/tmp}/aa-check.XXXXXX")"
trap 'rm -rf "$CHECK"' EXIT
aa extract -i "$AAR" -d "$CHECK"
diff -r "$SRC" "$CHECK"
echo "    extracted tree is identical to $SRC"
rm -rf "$CHECK"

ls -l "$AAR"
