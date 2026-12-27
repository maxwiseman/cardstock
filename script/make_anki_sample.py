"""Build the optional in-app walkthrough deck with anki==26.11."""
from pathlib import Path
from tempfile import TemporaryDirectory

from anki.collection import Collection
from anki.import_export_pb2 import ExportAnkiPackageOptions

output = Path(__file__).resolve().parents[1] / "App/Samples"
output.mkdir(exist_ok=True)
cards = [
    (r"What is the kinetic energy of a mass \(m\) moving at speed \(v\)?", r"\[K = \frac{1}{2}mv^2\]"),
    (r"Find the gravitational force between two point masses \(m_1\) and \(m_2\) separated by \(r\).",
     r"\[F = G\frac{m_1m_2}{r^2}\]"),
    (r"How does the position \(x\) relate to velocity \(v\) in one dimension?",
     r"\[x(t) = x_0 + \int_0^t v(\tau)\,d\tau\]"),
    ("Physicist who formulated the three laws of motion", "Isaac Newton"),
    ("Define inertia.", "The tendency of a body to resist changes in its velocity."),
    ("In what year did Newton publish the first edition of the Principia?", "1687"),
    ("Why does the speed of an object in uniform circular motion stay constant?",
     "The net force is perpendicular to the velocity, so it does no work."),
    (r"What is the magnitude of centripetal acceleration at speed \(v\) and radius \(r\)?",
     r"\[a_c=\frac{v^2}{r}\]"),
]

with TemporaryDirectory() as folder:
    collection = Collection(str(Path(folder) / "example.anki2"))
    deck = collection.decks.id("Motion & Forces")
    for front, back in cards:
        note = collection.new_note(collection.models.by_name("Basic"))
        note.fields = [front, back]
        note.tags = ["mechanics"]
        collection.add_note(note, deck)
    collection.export_anki_package(
        out_path=str(output / "Motion.apkg"),
        options=ExportAnkiPackageOptions(legacy=False, with_media=False),
        limit=None,
    )
    collection.close()
