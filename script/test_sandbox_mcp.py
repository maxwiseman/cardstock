"""Smoke test a running disposable Mac probe. Never target the installed app."""
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import time

app = Path(sys.argv[1]).resolve()
identifier = "com.maxwiseman.Cardstock.MCPProbe"
if plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"] != identifier:
    sys.exit("Expected a disposable MCPProbe build.")
signed = subprocess.check_output(["codesign", "-d", "--entitlements", "-", "--xml", app])
if not plistlib.loads(signed).get("com.apple.security.app-sandbox"):
    sys.exit("Probe is not sandboxed.")
library = Path.home() / "Library/Containers" / identifier / "Data/Library"
database = library / "Application Support/Cardstock/Library.sqlite"
if not database.is_file():
    sys.exit("Launch the probe to populate its example decks first.")
prefs = library / "Preferences" / identifier
binary = app / "Contents/MacOS/Cardstock"
env = dict(os.environ)
env.pop("CARDSTOCK_DB", None)


def access(enabled):
    subprocess.run(["defaults", "write", prefs, "allowLocalMCP", "-bool", str(enabled)], check=True)
    time.sleep(0.5)


def start(*args):
    return subprocess.Popen([binary, "--mcp", *args], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, text=True, env=env)


def request(client, method, **params):
    client.stdin.write(json.dumps(dict(jsonrpc="2.0", id=1, method=method, params=params)) + "\n")
    client.stdin.flush()
    line = client.stdout.readline()
    assert line, client.stderr.read()
    return json.loads(line)["result"]


def call(client, tool, **arguments):
    result = request(client, "tools/call", name=tool, arguments=arguments)
    assert not result["isError"], result
    return json.loads(result["content"][0]["text"])


access(True)
try:
    writer = start()
    reader = start("--read-only")
    assert request(writer, "initialize")["serverInfo"]["name"] == "cardstock"
    assert len(request(writer, "tools/list")["tools"]) == 20
    assert any(d["deck_id"].startswith("example-") for d in call(reader, "list_decks")["decks"])
    assert request(reader, "tools/call", name="create_deck", arguments={"name": "Denied"})["isError"]
    deck = call(writer, "create_deck", name="Sandbox check", question_bank=True)["deck_id"]
    call(writer, "add_cards", deck_id=deck, cards=[{"front": "Unit of force?", "back": "Newton"}])
    card = call(reader, "random_questions", deck_id=deck)["cards"][0]
    assert card["front"] == "Unit of force?"
    call(writer, "record_review", card_id=card["card_id"], grade="good")
    assert call(reader, "get_card", card_id=card["card_id"])["reviews"] == 1
    print("Shared example decks, 20 tools, read-only rejection, create, draw, review passed.")
finally:
    access(False)

for client in (writer, reader):
    output, error = client.communicate('{"jsonrpc":"2.0","id":2,"method":"ping"}\n', timeout=10)
    assert client.returncode and not output and "revoked" in error, (output, error)
with start() as blocked:
    output, error = blocked.communicate(timeout=10)
    assert blocked.returncode and not output and "Enable local MCP" in error, (output, error)
print("Both live clients and new connections blocked after revocation.")
