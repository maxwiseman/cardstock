"""Regenerate the three small import fixtures using anki==26.11 in a temporary collection."""
from base64 import b64decode
from pathlib import Path
from tempfile import TemporaryDirectory

from anki.collection import Collection
from anki.import_export_pb2 import ExportAnkiPackageOptions


output = Path(__file__).resolve().parents[1] / "Kit/Tests/CardKitTests/Fixtures"
output.mkdir(parents=True, exist_ok=True)
with TemporaryDirectory() as workspace:
    collection = Collection(str(Path(workspace) / "test.anki2"))
    examples = [
        ("Test::Signals", "Basic", ["<b>Ω</b> &amp; Ohms", "Resistance<br>R <img src='dot.png'>"]),
        ("Test::Signals", "Basic (and reversed card)", ["Energy", "Joule"]),
        ("Test::Space", "Cloze", ["{{c1::Venus::planet}} is {{c2::hot}}.", "Facts"]),
    ]
    for deck, model, fields in examples:
        note = collection.new_note(collection.models.by_name(model))
        note.fields = fields
        note.tags = ["science", "test"]
        collection.add_note(note, collection.decks.id(deck))
    collection.media.write_data(
        "dot.png", b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")
    )
    for legacy in [True, False]:
        collection.export_anki_package(
            out_path=str(output / ("legacy.apkg" if legacy else "modern.apkg")),
            options=ExportAnkiPackageOptions(legacy=legacy, with_media=True),
            limit=None,
        )
    collection.export_collection_package(str(output / "full.colpkg"), True, False)
