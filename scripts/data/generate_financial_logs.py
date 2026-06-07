#!/usr/bin/env python3
import argparse
import csv
import json
import random
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path


COLUMNS = [
    "transaction_id",
    "account_id",
    "region",
    "amount",
    "currency",
    "transaction_type",
    "status",
    "created_at",
    "updated_at",
]

REGIONS = ["APAC", "EU", "US", "VN", "SG", "JP"]
CURRENCIES = ["USD", "VND", "EUR", "JPY", "SGD"]
TRANSACTION_TYPES = ["deposit", "withdrawal", "transfer", "payment", "refund"]
STATUSES = ["success", "pending", "failed", "reversed"]


class CountingWriter:
    def __init__(self, handle):
        self.handle = handle
        self.bytes_written = 0

    def write(self, text):
        self.bytes_written += len(text.encode("utf-8"))
        return self.handle.write(text)


def parse_args():
    parser = argparse.ArgumentParser(
        description="Generate sharded Financial_Logs CSV files."
    )
    parser.add_argument(
        "--target-size-mb",
        type=float,
        default=500,
        help="Combined target size for generated CSV files in MiB.",
    )
    parser.add_argument(
        "--record-count",
        type=int,
        default=None,
        help="Generate an exact number of records instead of targeting file size.",
    )
    parser.add_argument(
        "--output-dir",
        default="data/generated",
        help="Directory for generated CSV and manifest files.",
    )
    parser.add_argument(
        "--seed",
        type=int,
        default=125,
        help="Random seed for reproducible generated data.",
    )
    parser.add_argument(
        "--progress-interval",
        type=int,
        default=50000,
        help="Print progress every N generated records.",
    )
    parser.add_argument(
        "--start-created-at",
        default="2026-01-01T00:00:00+00:00",
        help="Timestamp for the first generated record. ISO 8601 format.",
    )
    return parser.parse_args()


def parse_datetime(value):
    normalized = value.strip().replace("Z", "+00:00")
    dt = datetime.fromisoformat(normalized)
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


def isoformat(dt):
    return dt.isoformat(timespec="seconds")


def build_row(index, rng, start_created_at):
    account_id = rng.randint(1, 10_000_000)
    created_at = start_created_at + timedelta(seconds=index)
    updated_at = created_at + timedelta(seconds=rng.randint(0, 3600))
    amount_cents = rng.randint(100, 500_000_000)

    return {
        "transaction_id": str(uuid.UUID(int=rng.getrandbits(128))),
        "account_id": account_id,
        "region": rng.choice(REGIONS),
        "amount": f"{amount_cents / 100:.2f}",
        "currency": rng.choice(CURRENCIES),
        "transaction_type": rng.choice(TRANSACTION_TYPES),
        "status": rng.choice(STATUSES),
        "created_at": isoformat(created_at),
        "updated_at": isoformat(updated_at),
    }


def shard_name(account_id):
    return "shard-1" if account_id % 2 == 0 else "shard-2"


def file_size(path):
    return path.stat().st_size if path.exists() else 0


def main():
    args = parse_args()
    if args.target_size_mb <= 0:
        raise SystemExit("--target-size-mb must be greater than 0")
    if args.record_count is not None and args.record_count <= 0:
        raise SystemExit("--record-count must be greater than 0")
    if args.progress_interval <= 0:
        raise SystemExit("--progress-interval must be greater than 0")

    output_dir = Path(args.output_dir)
    output_dir.mkdir(parents=True, exist_ok=True)

    paths = {
        "shard-1": output_dir / "financial_logs_shard_1.csv",
        "shard-2": output_dir / "financial_logs_shard_2.csv",
    }
    manifest_path = output_dir / "financial_logs_manifest.json"

    handles = {}
    counting_handles = {}
    writers = {}
    counts = {"shard-1": 0, "shard-2": 0}
    sizes = {"shard-1": 0, "shard-2": 0}
    rng = random.Random(args.seed)
    start_created_at = parse_datetime(args.start_created_at)
    target_bytes = int(args.target_size_mb * 1024 * 1024)
    generated_records = 0

    try:
        for shard, path in paths.items():
            handle = path.open("w", newline="", encoding="utf-8")
            counting_handle = CountingWriter(handle)
            writer = csv.DictWriter(counting_handle, fieldnames=COLUMNS)
            writer.writeheader()
            handles[shard] = handle
            counting_handles[shard] = counting_handle
            writers[shard] = writer
            sizes[shard] = counting_handle.bytes_written

        while True:
            if args.record_count is not None:
                if generated_records >= args.record_count:
                    break
            elif sum(sizes.values()) >= target_bytes:
                break

            row = build_row(generated_records, rng, start_created_at)
            shard = shard_name(row["account_id"])
            writers[shard].writerow(row)
            counts[shard] += 1
            sizes[shard] = counting_handles[shard].bytes_written
            generated_records += 1

            if generated_records % args.progress_interval == 0:
                for handle in handles.values():
                    handle.flush()
                current_mb = sum(sizes.values()) / 1024 / 1024
                print(f"generated={generated_records} size_mib={current_mb:.2f}")
    finally:
        for handle in handles.values():
            handle.close()

    sizes = {shard: file_size(path) for shard, path in paths.items()}
    manifest = {
        "generated_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "target_size_mb": args.target_size_mb,
        "record_count_requested": args.record_count,
        "seed": args.seed,
        "start_created_at": isoformat(start_created_at),
        "total_records": generated_records,
        "total_size_bytes": sum(sizes.values()),
        "shards": {
            "shard-1": {
                "account_id_mod": 0,
                "records": counts["shard-1"],
                "size_bytes": sizes["shard-1"],
                "file": str(paths["shard-1"]),
            },
            "shard-2": {
                "account_id_mod": 1,
                "records": counts["shard-2"],
                "size_bytes": sizes["shard-2"],
                "file": str(paths["shard-2"]),
            },
        },
    }
    manifest_path.write_text(json.dumps(manifest, indent=2), encoding="utf-8")

    total_mb = manifest["total_size_bytes"] / 1024 / 1024
    print(f"done records={generated_records} size_mib={total_mb:.2f}")
    print(f"manifest={manifest_path}")


if __name__ == "__main__":
    main()
