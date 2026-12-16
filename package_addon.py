"""Build the portable WoW add-on from the TOC and its declared Lua files."""
from pathlib import Path
import re
import tempfile
import zipfile

from probe import SOURCE


ARCHIVE = Path(__file__).resolve().parent / "WoWGoldProbe.zip"


def package(source=SOURCE, destination=ARCHIVE):
    toc = source / (source.name + ".toc")
    entries = [toc.name]
    for line in toc.read_text(encoding="utf-8-sig").splitlines():
        name = line.strip()
        if not name or name.startswith("#"):
            continue
        if not re.fullmatch(r"[A-Za-z0-9_]+\.lua", name) or name in entries:
            raise ValueError(f"Unexpected or duplicate TOC entry: {name!r}")
        entries.append(name)
    if len(entries) == 1:
        raise ValueError("TOC contains no Lua files")
    with tempfile.TemporaryDirectory(dir=destination.parent) as folder:
        pending = Path(folder) / destination.name
        with zipfile.ZipFile(pending, "w") as z:
            for name in entries:
                entry = zipfile.ZipInfo(f"{source.name}/{name}")
                entry.create_system = 3
                entry.external_attr = 0o100644 << 16
                z.writestr(entry, (source / name).read_bytes(), zipfile.ZIP_DEFLATED)
        with zipfile.ZipFile(pending) as z:
            if z.testzip() is not None:
                raise ValueError("Archive verification failed")
        pending.replace(destination)
    return len(entries)


if __name__ == "__main__":
    print(f"Packed {package()} files into {ARCHIVE.name}")
