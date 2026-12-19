#!/usr/bin/env python3
"""Download the pinned MLX Qwen 3.5 9B Q4 checkpoint, resumably, with SHA-256 verification."""
import argparse
import hashlib
import json
import pathlib
import subprocess
import urllib.request

MODEL = "mlx-community/Qwen3.5-9B-4bit"
REVISION = "8b2b98c"  # resolved to a full immutable commit by the Hub API
DEFAULT = pathlib.Path.home() / "Library/Application Support/OSTTracker/Models/Qwen3.5-9B-4bit"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--destination", type=pathlib.Path)
    parser.add_argument("--size", choices=["9b", "4b"], default="9b")
    args = parser.parse_args()
    model = MODEL if args.size == "9b" else "mlx-community/Qwen3.5-4B-4bit"
    revision_hint = REVISION if args.size == "9b" else "0e7ffd5"
    default = DEFAULT if args.size == "9b" else DEFAULT.parent / "Qwen3.5-4B-4bit"
    root = (args.destination or default).expanduser().resolve()
    root.mkdir(parents=True, exist_ok=True)
    request = urllib.request.Request(f"https://huggingface.co/api/models/{model}/revision/{revision_hint}?blobs=true", headers={"User-Agent": "OSTTracker-model-installer"})
    with urllib.request.urlopen(request, timeout=60) as response:
        metadata = json.load(response)
    revision = metadata["sha"]
    files = []
    for item in metadata["siblings"]:
        name = item["rfilename"]
        if "/" not in name and (name.endswith((".json", ".jinja", ".safetensors", ".txt")) or name == "README.md"):
            files.append(item)
    print(f"Downloading {model} @ {revision} to {root}", flush=True)
    print(f"Total: {sum(item.get('size', 0) for item in files) / 1e9:.2f} GB", flush=True)
    manifest = {"model": model, "revision": revision, "files": {}}
    for item in files:
        name = item["rfilename"]
        destination = root / name
        size = item.get("size", 0)
        expected = item.get("lfs", {}).get("sha256")
        def valid(path):
            if not path.exists() or (size and path.stat().st_size != size):
                return False
            if expected:
                with path.open("rb") as source:
                    digest = hashlib.file_digest(source, "sha256").hexdigest()
                return digest == expected
            return True
        if not valid(destination):
            partial = root / (name + ".part")
            print(f"Fetching {name} ({size / 1e6:.1f} MB)", flush=True)
            subprocess.run(["curl", "-fL", "--retry", "5", "--retry-delay", "2", "--connect-timeout", "30", "-C", "-", "-o", str(partial), f"https://huggingface.co/{model}/resolve/{revision}/{name}?download=true"], check=True)
            if not valid(partial):
                raise RuntimeError(f"Verification failed: {name}. The partial file is retained for inspection.")
            partial.replace(destination)
        manifest["files"][name] = {"size": destination.stat().st_size, "sha256": expected}
        print(f"Verified {name}", flush=True)
    config = json.loads((root / "config.json").read_text())
    if config.get("quantization", {}).get("bits") != 4:
        raise RuntimeError("Checkpoint is not 4-bit quantized.")
    (root / "ost-model-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print("Model download complete and verified.", flush=True)


if __name__ == "__main__":
    main()
