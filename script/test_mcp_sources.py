"""Test explicit study sources through stdio with synthetic files only."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import subprocess
import tempfile

binary = Path(os.environ.get("CARDSTOCK_MCP_BINARY", Path(__file__).resolve().parents[1] / "Kit/.build/debug/cardstock-mcp"))


def write_pdf(path):
    """A three-page local slide deck, including a page with no selectable text."""
    objects = [
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Count 3 /Kids [4 0 R 6 0 R 8 0 R] >>",
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ]
    for line in ["Mass: Quantity of matter", "Force: Mass times acceleration", ""]:
        contents = f"BT /F1 16 Tf 40 360 Td ({line}) Tj ET\n" if line else "\n"
        objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 400] "
                       f"/Resources << /Font << /F1 3 0 R >> >> /Contents {len(objects) + 2} 0 R >>")
        objects.append(f"<< /Length {len(contents)} >>\nstream\n{contents}endstream")
    data = "%PDF-1.4\n"
    offsets = []
    for number, obj in enumerate(objects, 1):
        offsets.append(len(data))
        data += f"{number} 0 obj\n{obj}\nendobj\n"
    start = len(data)
    data += f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n"
    data += "".join(f"{offset:010d} 00000 n \n" for offset in offsets)
    data += f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{start}\n%%EOF\n"
    path.write_bytes(data.encode("ascii"))


@contextmanager
def server(*args):
    with subprocess.Popen([binary, *args], env=env, text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        def request(method, **params):
            proc.stdin.write(json.dumps(dict(jsonrpc="2.0", method=method, id=1, params=params)) + "\n")
            proc.stdin.flush()
            line = proc.stdout.readline()
            assert str(root) not in line and "Never disclose this" not in line, line
            return json.loads(line)["result"]

        def call(tool="read_source", *, reject=False, **arguments):
            result = request("tools/call", name=tool, arguments=arguments)
            assert result["isError"] == reject, result
            if not reject:
                return json.loads(result["content"][0]["text"])

        try:
            request("initialize", protocolVersion="2025-11-25")
            tools = request("tools/list")["tools"]
            yield {t["name"]: t for t in tools}, call
        finally:
            proc.stdin.close()
            assert proc.wait(timeout=10) == 0


with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    env = {**os.environ, "CARDSTOCK_DB": str(root / "Library.sqlite")}
    slides = root / "Mechanics Lecture.pdf"
    write_pdf(slides)
    notes = root / "Unit 1.md"
    notes.write_text("\n".join(["A: B"] * 50 + ["Energy: Capacity to do work"]), encoding="utf-8")
    large = root / "Theory.txt"
    text = "x" * 8201 + "\n" + "例" * 3800
    large.write_text(text, encoding="utf-8")
    private = root / "Private.txt"
    private.write_text("Never disclose this", encoding="utf-8")
    link = root / "Link.txt"
    link.symlink_to(private)
    folder = root / "Folder.pdf"
    folder.mkdir()
    pipe = root / "Pipe.txt"
    os.mkfifo(pipe)
    malformed = root / "Broken.pdf"
    malformed.write_bytes(b"invalid")
    non_utf8 = root / "Binary.md"
    non_utf8.write_bytes(b"\xff\x80")
    huge = root / "Oversized.txt"
    with huge.open("wb") as stream:
        stream.truncate(2 * 1024 * 1024 + 1)
    for value in ["relative.pdf", "https://example.invalid/excerpt.pdf", folder, pipe, link,
                  malformed, non_utf8, huge, root / "Missing.txt"]:
        rejected = subprocess.run([binary, "--source", value], env=env, input="", text=True,
                                  capture_output=True, timeout=5)
        assert rejected.returncode != 0 and not rejected.stdout and "Cardstock:" in rejected.stderr, value
    for flags in [["--source"], ["--source", notes] * 9, ["--readonly"], ["--read-onyl", "--source", notes], [private]]:
        rejected = subprocess.run([binary, *flags], env=env, input="", text=True, capture_output=True, timeout=5)
        assert rejected.returncode != 0 and not rejected.stdout and "Cardstock:" in rejected.stderr
    help_text = subprocess.run([binary, "--help"], env=env, input="", text=True, capture_output=True, timeout=5)
    assert help_text.returncode == 0 and "--read-only" in help_text.stdout and "--source" in help_text.stdout
    assert not Path(env["CARDSTOCK_DB"]).exists()
    for flags, expected in [((), 20), (("--read-only",), 9)]:
        with server(*flags) as (tools, call):
            assert len(tools) == expected and "read_source" not in tools
            call(reject=True, source_id="source-1")
    with server("--source", slides, "--source", notes, "--source", large) as (tools, call):
        assert len(tools) == 21 and tools["read_source"]["annotations"]["readOnlyHint"]
        metadata = call()["sources"]
        assert [s["page_count"] for s in metadata] == [3, 2, 1]
        assert [s["name"] for s in metadata] == [slides.name, notes.name, large.name]
        assert all(set(s) == {"name", "source_id", "page_count"} for s in metadata)
        pdf, md, txt = [s["source_id"] for s in metadata]
        call(reject=True, path=str(private))
        call(reject=True, source_id=str(private))
        call(reject=True, source_id=pdf, path=str(private))
        call(reject=True, source_id="source-9")
        call(reject=True, page=1)
        for bad_page in [0, 4, True, "1"]:
            call(reject=True, source_id=pdf, page=bad_page)
        call(reject=True, source_id=md, offset=5000)
        assert call(source_id=pdf)["sections"][0]["text"].startswith("Mass:")
        excerpt = call(source_id=pdf, page=2)
        assert excerpt["next_page"] == 3 and len(excerpt["sections"]) == 1
        assert excerpt["sections"][0]["source"] == "Mechanics Lecture.pdf, page 2"
        assert excerpt["sections"][0]["text"].strip() == "Force: Mass times acceleration"
        empty = call(source_id=pdf, page=3)
        assert empty["sections"] == [] and "OCR" in empty["message"]
        # An already authorized path cannot be redirected during the session.
        notes.unlink()
        notes.symlink_to(private)
        selected = call(source_id=md, page=2)
        assert selected["sections"][0]["text"] == "Energy: Capacity to do work"
        assert selected["sections"][0]["source"] == "Unit 1.md, line 51"
        offset = 0
        joined = ""
        while True:
            part = call(source_id=txt, offset=offset)
            chars = part["sections"][0]["text"]
            assert 0 < len(chars) <= 4000 and len(chars.encode()) <= 8000
            assert part["sections"][0]["source"] == ("Theory.txt, line 1" if chars.startswith("x") else "Theory.txt, line 2")
            joined += chars
            if "next_offset" not in part:
                break
            assert part["next_offset"] > offset
            offset = part["next_offset"]
        assert joined == text
        deck = call("create_deck", name="Study")["deck_id"]
        plan = call("propose_cards_from_notes", deck_id=deck, sections=excerpt["sections"] + selected["sections"])
        assert plan["total"] == 2 and not plan["applied"]
        assert not call("list_cards", deck_id=deck)["cards"]
        ids = call("apply_proposal", proposal_id=plan["proposal_id"], confirmed=True)["card_ids"]
        card = call("get_card", card_id=ids[0])
        assert card["front"] == "Force" and card["source"] == "Mechanics Lecture.pdf, page 2"
    with server("--source", slides, "--read-only") as (tools, call):
        assert len(tools) == 10 and all(t["annotations"]["readOnlyHint"] for t in tools.values())
        assert len(call()["sources"]) == 1
        assert call(source_id=pdf, page=2)["sections"] == excerpt["sections"]
        call(reject=True, source_id=md)
        call("propose_cards_from_notes", reject=True, deck_id=deck, sections=excerpt["sections"])
    print("Passed source isolation, PDF pages, note chunks, proposal review and read-only checks.")
