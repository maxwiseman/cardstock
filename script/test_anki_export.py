"""Run with a Python environment containing anki==26.11.

The Swift test produces a disposable package. Anki imports it twice into
isolated collections with and without the optional deck presets.
"""

import json
import os
import subprocess
from importlib.metadata import version
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from anki.collection import Collection
from anki.import_export_pb2 import ImportAnkiPackageOptions, ImportAnkiPackageRequest


def verify(package, include_presets):
    with ZipFile(package) as archive:
        files = {name: archive.read(path) for path, name in json.loads(archive.read("media")).items()}
    assert len(files) == 4
    collection = Collection(str(package.with_name(f"test-{include_presets}.anki2")))
    try:
        request = ImportAnkiPackageRequest(
            package_path=str(package),
            options=ImportAnkiPackageOptions(
                with_scheduling=include_presets, with_deck_configs=include_presets,
            ),
        )
        assert len(collection.import_anki_package(request).log.new) == 4
        cards = [collection.get_card(cid) for cid in collection.find_cards("")]
        assert len(cards) == 4
        assert all(collection.decks.name(c.did) == "Physics & Math::Unit 2" for c in cards)
        assert all(c.note_type()["name"] == "Cardstock Basic" and c.reps == 0 for c in cards)
        sample = next(c for c in cards if c.note()["Front"].startswith("Compare"))
        assert r"Compare &lt;a&gt; &amp; b<br>\(x &lt; y\)" in sample.question()
        assert r"Yes &gt; no \[\frac{1}{2}\]" in sample.answer()
        assert set(sample.note().tags) == {"quiz", "algebra", "Cardstock::Category::Key%20Ideas"}
        assert not sample.question_av_tags() and len(sample.answer_av_tags()) == 1
        clip = next(c for c in cards if c.note()["Back"] == "Silence")
        assert len(clip.question_av_tags()) == 1
        assert any(c.note().fields == ["Double 3", "6"] for c in cards)
        diagram = next(c for c in cards if c.note()["Front"].startswith("Which color?"))
        assert '<img src="' in diagram.question() and '<img src="' in diagram.note()["Back"]
        assert diagram.note()["Back"] not in diagram.question()
        for name, data in files.items():
            assert (Path(collection.media.dir()) / name).read_bytes() == data
            assert data.startswith(b"RIFF" if name.endswith(".wav") else b"\x89PNG")
        check = collection.media.check()
        assert not check.missing and not check.unused, check.report
        assert len(collection.import_anki_package(request).log.duplicate) == 4
        assert len(collection.find_cards("")) == 4
    finally:
        collection.close()


if __name__ == "__main__":
    with TemporaryDirectory() as directory:
        package = Path(directory) / "test.apkg"
        subprocess.run(
            ["swift", "test", "--package-path", "Kit", "-j", "2", "--filter", "AnkiExportTests"],
            cwd=Path(__file__).resolve().parents[1],
            env={**os.environ, "CARDSTOCK_ANKI_SMOKE_OUTPUT": str(package)},
            check=True,
        )
        for presets in (False, True):
            verify(package, presets)
        print(f"Anki {version('anki')} verified editable notes, math, tags, media and duplicate handling.")
