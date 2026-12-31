"""Copy only named XCUITest attachments, never a developer's phone photos."""
import json
from pathlib import Path
import re
import shutil
import sys

LABEL = re.compile(
    r"00-original-simulator|01-analysis|02-recommended-film|03-ocr|04-film-menu|"
    r"05-film-prints|06-photographers|07-composition|08-camera-controls|"
    r"09-portrait|10-landscape|11-night|12-portrait-guide|13-portrait-framing|"
    r"14-portrait-close|15-portrait-full|16-portrait-print|17-portrait-standing|18-portrait-settings|"
    r"19-portrait-save|20-portrait-denied|21-romy-sequence|error-[a-z-]+"
)


def named_files(node, source):
    if isinstance(node, list):
        for item in node:
            yield from named_files(item, source)
    if isinstance(node, dict):
        values = [v for v in node.values() if isinstance(v, str)]
        names = [Path(v).name for v in values if v.lower().endswith(".png")]
        if isinstance(node.get("exportedFileName"), str):
            names.insert(0, Path(node["exportedFileName"]).name)
        label = LABEL.search(" ".join(values))
        if label:
            for name in names:
                candidate = source / name
                if candidate.is_file() and candidate.read_bytes()[:8] == b"\x89PNG\r\n\x1a\n":
                    yield candidate, label.group().rstrip("-")
                    break
        for value in node.values():
            yield from named_files(value, source)


def export(source, destination):
    destination.mkdir(parents=True, exist_ok=True)
    manifest = source / "manifest.json"
    if manifest.exists():
        shutil.copyfile(manifest, destination / manifest.name)
        records = json.loads(manifest.read_text(encoding="utf-8"))
        for image, label in named_files(records, source):
            filename = destination / (label + ".png")
            shutil.copyfile(image, filename)
            print(filename.name)
    # Keep the raw image when a new version of Xcode changes its manifest format.
    if not any(destination.glob("[0-9]*.png")):
        for image in source.glob("*.png"):
            shutil.copyfile(image, destination / image.name)


if __name__ == "__main__":
    export(Path(sys.argv[1]), Path(sys.argv[2]))
