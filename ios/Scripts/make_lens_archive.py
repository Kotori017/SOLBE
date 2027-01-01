"""Pack .lenspack directories or one .mlpackage / .mlmodelc into a SOLBE .aar."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import struct
import tempfile

import lzfse

BLOCK = 4 << 20


def header(path, source, size=None, digest=None):
    """AA01 subset emitted by make_model_archive.sh for directories and regular files."""
    name = path.encode("ascii")
    seconds, nanos = divmod(source.stat().st_mtime_ns, 1_000_000_000)
    directory = size is None
    mode = (0o755 if not path else 0o700) if directory else 0o600
    fields = (b"TYP1" + (b"D" if directory else b"F") + b"PATP" + struct.pack("<H", len(name)) + name
              + b"MOD2" + struct.pack("<H", mode) + b"MTMT" + struct.pack("<qI", seconds, nanos))
    if not directory:
        fields += b"SH2H" + digest + b"DATB" + struct.pack("<I", size)
    return b"AA01" + struct.pack("<H", len(fields) + 6) + fields


def lens_records(packs):
    yield header("", packs[0].parent)
    seen = set()
    for pack in packs:
        if (pack.is_symlink() or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]{0,95}\.lenspack", pack.name)
                or pack.name.lower() in seen):
            raise ValueError(f"Invalid or duplicate pack: {pack}")
        seen.add(pack.name.lower())
        manifest = pack / "manifest.json"
        atlas = pack / "psf_atlas.bin"
        for source in (manifest, atlas):
            if source.is_symlink() or not source.is_file() or not 0 < source.stat().st_size < 2**32:
                raise ValueError(f"Expected a nonempty regular file smaller than 4 GiB: {source}")
        data = json.loads(manifest.read_text(encoding="utf-8"))
        if (data["format"] != "lenspack" or data["version"] != 3 or data["lens"]["id"] != pack.stem
                or data["atlas"]["file"] != atlas.name or data["atlas"]["bytes"] != atlas.stat().st_size):
            raise ValueError(f"Manifest does not match {pack}")
        yield header(pack.name, pack)
        for source in (manifest, atlas):
            yield from file_records(f"{pack.name}/{source.name}", source)


def file_records(path, source):
    size = source.stat().st_size
    if size >= 2**32:
        raise ValueError(f"AA01 DATB requires a file smaller than 4 GiB: {source}")
    with source.open("rb") as stream:
        digest = hashlib.sha256()
        while chunk := stream.read(BLOCK):
            digest.update(chunk)
        yield header(path, source, size, digest.digest())
        stream.seek(0)
        actual = hashlib.sha256()
        while chunk := stream.read(BLOCK):
            actual.update(chunk)
            yield chunk
        if stream.tell() != size or actual.digest() != digest.digest():
            raise ValueError(f"Input changed during packing: {source}")


def model_records(root, directory):
    yield header("" if root == directory else directory.relative_to(root).as_posix(), directory)
    for source in sorted(directory.iterdir()):
        path = source.relative_to(root).as_posix()
        if source.is_symlink() or "\\" in path:
            raise ValueError(f"Invalid model entry: {source}")
        if source.is_dir():
            yield from model_records(root, source)
        elif source.is_file():
            yield from file_records(path, source)
        else:
            raise ValueError(f"Expected a regular file or directory: {source}")


def write_archive(output, packs):
    root = packs[0]
    if root.suffix in (".mlpackage", ".mlmodelc"):
        if len(packs) != 1 or root.is_symlink() or not root.is_dir():
            raise ValueError("Expected one model directory")
        names = ("depthpro2-s_w1.aar", "depthpro2-h_t2_w8.aar", "lama_w1.aar")
        if output.name not in names:
            raise ValueError(f"Expected one of: {', '.join(names)}")
        if root.resolve() in output.resolve().parents:
            raise ValueError("Output must be outside the model directory")
        if root.suffix == ".mlpackage":
            if not (root / "Manifest.json").is_file() or not (root / "Data").is_dir():
                raise ValueError("Expected Manifest.json and Data/ in .mlpackage")
        elif not (root / "model.mil").is_file():
            raise ValueError("Expected model.mil in .mlmodelc")
        records = model_records(root, root)
    else:
        if not output.name.startswith("lenspacks") or output.suffix != ".aar":
            raise ValueError("The app expects a lenspacks*.aar filename")
        records = lens_records(packs)
    if output.exists():
        raise FileExistsError(output)
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        stage = Path(tmp) / "archive"
        with stage.open("wb") as stream:
            stream.write(b"pbze" + struct.pack(">Q", BLOCK))
            pending = bytearray()

            def flush():
                compressed = lzfse.compress(bytes(pending))
                if len(compressed) >= len(pending):
                    compressed = bytes(pending)  # pbze marks a stored block by equal sizes
                stream.write(struct.pack(">QQ", len(pending), len(compressed)))
                stream.write(compressed)
                pending.clear()

            for record in records:
                view = memoryview(record)
                while view:
                    n = min(BLOCK - len(pending), len(view))
                    pending.extend(view[:n])
                    view = view[n:]
                    if len(pending) == BLOCK:
                        flush()
            if pending:
                flush()
        stage.rename(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("packs", type=Path, nargs="+")
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    try:
        write_archive(args.out, args.packs)
    except (ValueError, KeyError, OSError, TypeError) as exc:
        parser.error(str(exc))
    print(f"{args.out}: {args.out.stat().st_size} bytes")
