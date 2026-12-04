#!/usr/bin/env python3
"""Verify the pinned Skynet checkpoint and emit its staging receipt."""

import argparse
import hashlib
import json
import pathlib
import sys
import urllib.request

MODEL = "Qwen/Qwen4-35B-A3B"
REVISION = "849378c8db0d4537b7c6731738147378729d8920"
SHARDS = {f"model-{i:05d}-of-00033.safetensors" for i in range(1, 34)}
TREE = f"https://huggingface.co/api/models/{MODEL}/tree/{REVISION}?recursive=true&expand=false"


def upstream_tree():
    with urllib.request.urlopen(TREE, timeout=30) as response:
        if 'rel="next"' in response.headers.get("Link", ""):
            raise ValueError("Upstream tree is paginated; refusing partial verification")
        return json.load(response)


def verify(checkpoint, tree):
    if checkpoint.is_symlink() or not checkpoint.is_dir():
        raise ValueError("Checkpoint must be a real directory")
    files = {}
    directories = set()
    for entry in tree:
        name = entry["path"]
        path = pathlib.PurePosixPath(name)
        if not path.parts or path.is_absolute() or ".." in path.parts or str(path) != name:
            raise ValueError(f"Unexpected upstream path: {name}")
        if entry["type"] == "file":
            files[name] = entry
        elif entry["type"] == "directory":
            directories.add(name)
        else:
            raise ValueError(f"Unexpected upstream entry type: {name}")

    if {name for name in files if name.endswith(".safetensors")} != SHARDS:
        raise ValueError("Upstream tree does not contain exactly the expected 33 shards")
    actual_files = set()
    for path in checkpoint.rglob("*"):
        name = path.relative_to(checkpoint).as_posix()
        if path.is_symlink():
            raise ValueError(f"Symlink not allowed: {name}")
        if path.is_file():
            actual_files.add(name)
        elif not path.is_dir() or name not in directories:
            raise ValueError(f"Unexpected directory or non-regular file: {name}")
    if actual_files != files.keys():
        raise ValueError(f"Unexpected files: {sorted(actual_files - files.keys())}; "
                         f"missing files: {sorted(files.keys() - actual_files)}")

    for name, entry in sorted(files.items()):
        file = checkpoint / name
        size = entry["size"]
        if file.stat().st_size != size:
            raise ValueError(f"Size mismatch: {name}")
        with file.open("rb") as stream:
            if "lfs" in entry:
                digest = hashlib.file_digest(stream, "sha256").hexdigest()
                expected = entry["lfs"]["oid"]
            else:
                git_blob = hashlib.sha1(f"blob {size}\0".encode())
                while chunk := stream.read(1024 * 1024):
                    git_blob.update(chunk)
                digest = git_blob.hexdigest()
                expected = entry["oid"]
        if digest != expected:
            raise ValueError(f"Hash mismatch: {name}")

    index = json.loads((checkpoint / "model.safetensors.index.json").read_text())
    if set(index["weight_map"].values()) != SHARDS:
        raise ValueError("Safetensors index does not reference exactly the expected shards")
    config = json.loads((checkpoint / "config.json").read_text())
    if config["text_config"]["dtype"] != "bfloat16" or "quantization_config" in config:
        raise ValueError("Checkpoint is not the expected unquantized BF16 model")
    return {
        "model": MODEL,
        "revision": REVISION,
        "safetensors_shards": len(SHARDS),
        "bytes": sum(entry["size"] for entry in files.values()),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("checkpoint", type=pathlib.Path)
    args = parser.parse_args()
    try:
        receipt = verify(args.checkpoint, upstream_tree())
    except (OSError, ValueError, KeyError) as error:
        sys.exit(f"Checkpoint verification failed: {error}")
    print(json.dumps(receipt, indent=2))


if __name__ == "__main__":
    main()
