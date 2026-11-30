"""Copy the maintained guide into the current App Store release packet."""

import json
import shutil
from pathlib import Path


def main():
    source = Path(__file__).resolve().parent
    store = source.parent / "app-store"
    candidate = json.loads((store / "metadata-en-US.json").read_text())["candidate"]
    release = store / f"distribution-{candidate['version']}-{candidate['build']}"
    prefix = f"../app-store/{release.name}/"
    content = (source / "index.html").read_text()
    if prefix not in content:
        raise ValueError("The maintained guide must reference the current release's media.")

    # The exported HTML lives beside the PDFs and video, one level below the screenshots.
    content = content.replace(prefix + "Guide/", "").replace(prefix, "../")
    if "../app-store/" in content:
        raise ValueError("The offline guide still references media outside the release.")
    destination = release / "Guide"
    destination.mkdir(parents=True, exist_ok=True)
    (destination / "index.html").write_text(content)
    for name in ["guide.css", "guide.js", "robot-greeting.png"]:
        shutil.copyfile(source / name, destination / name)


if __name__ == "__main__":
    main()
