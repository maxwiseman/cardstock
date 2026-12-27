"""Verify that only agent-supplied excerpts reach the card drafting tools."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import subprocess
import tempfile

binary = Path(os.environ.get("CARDSTOCK_MCP_BINARY", Path(__file__).resolve().parents[1] / "Kit/.build/debug/cardstock-mcp"))


@contextmanager
def server(*args):
    with subprocess.Popen([binary, *args], env=env, text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        def request(method, **params):
            proc.stdin.write(json.dumps(dict(jsonrpc="2.0", method=method, id=1, params=params)) + "\n")
            proc.stdin.flush()
            line = proc.stdout.readline()
            assert str(root) not in line and "Never disclose this" not in line, line
            return json.loads(line)["result"]

        def call(tool, *, reject=False, **arguments):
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
    private = root / "Private.pdf"
    private.write_text("Never disclose this", encoding="utf-8")
    for flags in [["--source", private], ["--source"], ["--readonly"], [private]]:
        attempt = subprocess.run([binary, *flags], env=env, capture_output=True, text=True, input="", timeout=10)
        assert attempt.returncode and "Unknown argument" in attempt.stderr
    assert not (root / "Library.sqlite").exists()
    help_text = subprocess.check_output([binary, "--help"], env=env, text=True)
    assert "--source" not in help_text and "--read-only" in help_text

    sections = [{"text": "Force: Mass times acceleration", "source": "Mechanics Lecture.pdf, page 2"}]
    with server() as (tools, call):
        assert len(tools) == 20 and "read_source" not in tools
        call("read_source", reject=True, path=str(private))
        deck = call("create_deck", name="Study")["deck_id"]
        call("propose_cards_from_notes", reject=True, deck_id=deck, sections=sections, path=str(private))
        plan = call("propose_cards_from_notes", deck_id=deck, sections=sections)
        assert plan["total"] == 1 and not plan["applied"]
        assert not call("list_cards", deck_id=deck)["cards"]
        ids = call("apply_proposal", proposal_id=plan["proposal_id"], confirmed=True)["card_ids"]
        card = call("get_card", card_id=ids[0])
        assert card["front"] == "Force" and card["source"] == sections[0]["source"]
    with server("--read-only") as (tools, call):
        assert len(tools) == 9 and "read_source" not in tools
        call("read_source", reject=True, path=str(private))
        call("propose_cards_from_notes", reject=True, deck_id=deck, sections=sections)
    print("Passed document rejection, cited excerpts, preview, confirmation and read-only checks.")
