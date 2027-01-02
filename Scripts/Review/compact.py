"""Pack an audited arm64 IPA and small visual receipts for metered connections."""
from pathlib import Path
import hashlib
import json
import os
import shutil
import subprocess
import sys
import zlib
from functools import lru_cache
from PIL import Image


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def packed_size(folder):
    # Allow for a filename, header and ZIP directory entry on every member.
    return sum(len(zlib.compress(p.read_bytes())) + 512
               for p in folder.rglob("*") if p.is_file())


@lru_cache(maxsize=1)
def encoder():
    convert = shutil.which("magick") or shutil.which("convert")
    if convert:
        return "magick", convert
    binary = shutil.which("ffmpeg")
    if not binary:
        # Use the temporary review venv on GitHub only. Nothing is installed
        # in the camera, on an iPhone, or on the reader's computer.
        assert os.environ.get("GITHUB_ACTIONS") == "true"
        assert os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted"
        assert sys.prefix != sys.base_prefix and sys.platform == "linux"
        subprocess.run([sys.executable, "-m", "pip", "install", "--only-binary=:all:",
                        "--disable-pip-version-check", "-q", "imageio-ffmpeg==0.6.0"], check=True)
        from imageio_ffmpeg import get_ffmpeg_exe
        binary = get_ffmpeg_exe()
    return "ffmpeg", binary


def jpeg(path, side, quality):
    # Only export reduced previews of the verified UI-test attachments.
    # Keep the full pixel data of every reference in the separate gallery.
    mode, binary = encoder()
    if mode == "magick":
        args = [binary, str(path), "-resize", f"{side}x{side}>", "-strip", "-quality", str(quality), "jpeg:-"]
    else:
        args = [binary, "-v", "error", "-i", str(path), "-frames:v", "1", "-vf",
                f"scale={side}:{side}:force_original_aspect_ratio=decrease:flags=lanczos",
                "-q:v", str(max(2, (100-quality)//3-1)), "-pix_fmt", "yuvj420p",
                "-f", "image2pipe", "-vcodec", "mjpeg", "-"]
    return subprocess.check_output(args)


def bundle(report, folder, gallery, ipa):
    assert os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted"
    ident = str(report["package"])
    checked = [r for r in report.values() if isinstance(r, dict) and
               str(r.get("run")) == ident and r.get("ipaSHA256") == sha(ipa)]
    if not checked:
        return
    [match] = checked
    assert len(match["passes"]) == 3 and all(p["passed"] >= 90 and p["failed"] == p["skipped"] == 0
                                             for p in match["passes"])
    dest = folder / "ready"
    dest.mkdir()
    package = dest / "DokaFree-1.5.ipa"
    shutil.copyfile(ipa, package)
    assert sha(package) == match["ipaSHA256"]
    budget = 1_805_000 - packed_size(folder)
    assert budget > 350_000
    receipts = {}
    files = {int(p.name[:2]): p for p in gallery.glob("[0-9][0-9]-*.png")}
    required = [36, 37, 38, 39, 40, 30, 29, 31, 32, 33, 34, 35, 12, 18, 9, 16, 5, 3, 1, 2, 6, 10, 11, 17]
    for test, numbers in [("sequence", [21, 41]), ("picker", [22, 23, 24]),
                          ("metal", [26, 28]), ("photos", [19, 20])]:
        if test in report or test + "27" in report:
            required.extend(numbers)
    # Allocate more bytes to multi-panel proofs and phone controls used in
    # the printed guide. Never let the first few screenshots crowd out a
    # later feature. Unused space rolls over to the next image.
    weights = {30: 100, 21: 63, 5: 53, 16: 43, 6: 34, 40: 78, 36: 56, 37: 46, 38: 51, 39: 45, 41: 65}
    for n in (29, 31, 32, 33, 34, 35, 12, 18, 9):
        weights[n] = 36
    remaining = sum(weights.get(n, 26) for n in required)
    optional = [14, 15, 8, 13, 4, 7, 25, 27]
    for n in required + optional:
        if n not in files and n in optional:
            continue
        path = files[n]
        assert sha(path) == report["screens"][path.name]
        allowance = min(budget, 24_000)
        if n in required:
            weight = weights.get(n, 26)
            allowance = min(int(budget * weight / remaining), weight * 1024)
            remaining -= weight
        if allowance < 14_000:
            assert n not in required
            continue
        long_edge = 1230 if n in (21, 30, 40, 41) else 1040 if n in weights else 810
        for scale, q in [(1, 87), (1, 78), (0.92, 72), (0.83, 69), (0.76, 64),
                         (0.67, 60), (0.59, 56), (0.51, 53), (0.44, 49)]:
            data = jpeg(path, int(long_edge * scale), q)
            if len(data) + 512 <= allowance:
                break
        else:
            assert n not in required, path.name
            continue
        thumb = dest / (path.stem + ".jpg")
        thumb.write_bytes(data)
        with Image.open(thumb) as image:
            assert image.format == "JPEG"
            dims = image.size
            image.verify()
        receipts[thumb.name] = dict(sha256=sha(thumb), png=sha(path), size=dims)
        print("Review thumbnail", n, dims, len(data))
        budget -= len(data) + 512
    manifest = dict(source=report["sha"], run=report["package"], ipa=sha(package), previews=receipts)
    (dest / "receipt.json").write_text(json.dumps(manifest, indent=2), encoding="utf8")
    assert packed_size(folder) <= 1_840_000
    print("DOKA_POCKET", package.stat().st_size, len(receipts), packed_size(folder), sha(package))
