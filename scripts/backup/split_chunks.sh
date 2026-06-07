#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<USAGE
Usage: bash scripts/backup/split_chunks.sh <input_file> <output_dir> <chunk_size_mb> [prefix]

Example:
  bash scripts/backup/split_chunks.sh backups/full/id/shard-1/backup.dump backups/full/id/shard-1 64 backup.dump.part-
USAGE
}

if [[ $# -lt 3 || $# -gt 4 ]]; then
  usage >&2
  exit 1
fi

INPUT_FILE="$1"
OUTPUT_DIR="$2"
CHUNK_SIZE_MB="$3"
PREFIX="${4:-backup.part-}"

if [[ ! -f "$INPUT_FILE" ]]; then
  echo "[ERROR] Input file not found: $INPUT_FILE" >&2
  exit 1
fi

if ! [[ "$CHUNK_SIZE_MB" =~ ^[0-9]+$ ]] || [[ "$CHUNK_SIZE_MB" -le 0 ]]; then
  echo "[ERROR] chunk_size_mb must be a positive integer" >&2
  exit 1
fi

mkdir -p "$OUTPUT_DIR"
rm -f "$OUTPUT_DIR/$PREFIX"*

split -b "${CHUNK_SIZE_MB}M" -d -a 4 "$INPUT_FILE" "$OUTPUT_DIR/$PREFIX"

chunk_count="$(find "$OUTPUT_DIR" -maxdepth 1 -type f -name "$PREFIX*" | wc -l)"
if [[ "$chunk_count" -eq 0 ]]; then
  echo "[ERROR] No chunks created for $INPUT_FILE" >&2
  exit 1
fi

echo "[OK] Created $chunk_count chunks in $OUTPUT_DIR"
