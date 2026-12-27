"""Rebuild just the two image occlusion packages with anki==26.11."""

from pathlib import Path
from struct import pack
from tempfile import TemporaryDirectory
from zlib import compress, crc32

from anki.collection import Collection
from anki.import_export_pb2 import ExportAnkiPackageOptions


def palette():
    """A 240 × 100 PNG with three colored swatches on a white background."""
    def chunk(kind, content):
        return pack(">I", len(content)) + kind + content + pack(">I", crc32(kind + content))

    margin = bytes.fromhex("ffffff") * 24
    plain = b"\0" + margin * 10
    swatches = [bytes.fromhex(color) * 48 for color in ("e93838", "f3d423", "004ffa")]
    row = b"\0" + margin + margin.join(swatches) + margin
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", pack(">2I5B", 240, 100, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", compress(plain * 25 + row * 50 + plain * 25))
        + chunk(b"IEND", b"")
    )


output = Path(__file__).resolve().parents[1] / "Kit/Tests/CardKitTests/Fixtures"
output.mkdir(parents=True, exist_ok=True)
with TemporaryDirectory() as directory:
    root = Path(directory)
    image = root / "palette.png"
    image.write_bytes(palette())
    collection = Collection(str(root / "test.anki2"))
    collection.add_image_occlusion_notetype()
    model = collection.models.by_name("Image Occlusion")
    deck = collection.decks.id("Palette")
    collection.decks.select(deck)

    def add(occlusions, header="", extra=""):
        collection.add_image_occlusion_note(
            notetype_id=model["id"], image_path=str(image), occlusions=occlusions,
            header=header, back_extra=extra, tags=["paint", "Cardstock::Category::Colors"],
        )
        return collection.db.scalar("SELECT max(id) FROM notes")

    def rect(number, left, properties=""):
        return (
            f"{{{{c{number}::image-occlusion:rect:left={left}:top=.25:"
            f"width=.2:height=.5{properties}}}}}<br>"
        )

    # Confirm the Anki backend understands each target, including the gap
    # left by the ellipse when Cardstock imports the rectangular targets.
    mixed = add(
        rect(1, ".1") + "{{c2::image-occlusion:ellipse:left=.4:top=.25:rx=.1:ry=.25}}<br>" + rect(3, ".7"),
        "<div>Which <b>color</b> is hidden?</div>", "<div>Primary colors</div>",
    )
    parsed = collection.get_image_occlusion_note(mixed).note
    assert sorted((x.ordinal, x.shapes[0].shape) for x in parsed.occlusions) == [
        (1, "rect"), (2, "ellipse"), (3, "rect")
    ]
    assert sorted(collection.db.list("SELECT ord FROM cards WHERE nid=?", mixed)) == [0, 1, 2]
    add(rect(4, ".4"))
    add(rect(1, ".1") + rect(1, ".7"), "Grouped")
    add(rect(1, ".1", ":oi=1") + rect(2, ".7", ":oi=1"), "Hide All")
    add(rect(1, ".4", ":angle=500"), "Rotated")
    add(rect(1, ".1") + "{{c0::image-occlusion:text:left=.2:top=.2:text=Note}}<br>", "Annotated")

    # Exercise missing and undecodable package media, too.
    collection.media.write_data("broken.png", b"not an image")
    for filename in ("missing.png", "broken.png"):
        note = collection.new_note(model)
        note.fields = [rect(1, ".1"), f'<img src="{filename}">', "Broken image", "", ""]
        collection.add_note(note, deck)
    basic = collection.new_note(collection.models.by_name("Basic"))
    basic.fields = ["Color of a lemon", "Yellow"]
    collection.add_note(basic, deck)
    assert collection.db.scalar("SELECT count(*) FROM cards") == 12
    for legacy in (True, False):
        name = "diagram-legacy.apkg" if legacy else "diagram-modern.apkg"
        collection.export_anki_package(
            out_path=str(output / name),
            options=ExportAnkiPackageOptions(legacy=legacy, with_media=True),
            limit=None,
        )
    collection.close()
