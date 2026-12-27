# Sandbox feasibility check

The Mac executable accepts `--mcp` before initializing any windows, sync or
example data. The GUI and each stdio process open separate SQLite connections
inside the same app container. The app observes changes through its existing
data-version polling. The server does not listen on a network port.

In the sandbox build, turn on **Settings → General → Allow Local MCP Access**.
This gives **any local program** that can launch the binary access to all decks
and progress. Switch it off to reject new connections and the next request on
existing ones. An operation already in progress can finish. Use a trusted client.

Point the client at the exact copy of the app you launched. For example, after
installation in Applications, this configuration requests only read tools.

```json
{
  "mcpServers": {
    "cardstock": {
      "command": "/Applications/Cardstock.app/Contents/MacOS/Cardstock",
      "args": ["--mcp", "--read-only"]
    }
  }
}
```

Remove `--read-only` for all 20 tools. This flag restricts that client session.
The app's switch controls the bundled server only. Agents extract document text themselves and can [send cited excerpts](Agents.md#create-cards-from-notes-or-slides). Neither server opens source documents.

For development, [script/cardstock-mcp](../script/cardstock-mcp) runs a separate standalone Swift executable outside the app sandbox. It does not use the bundled server’s access switch or the sandbox library. Set `CARDSTOCK_DB` to a test database when using it.

## Reproduce with a disposable library

Use a clean checkout on macOS without `Local.xcconfig` so the probe has no CloudKit
configuration. Run from the repository root with a separate bundle ID and local signature. Keep the test app open while testing.
The smoke test enables access for this probe, writes a test deck and review,
then disables access. The probe's container retains the test data.

```sh
xcodebuild -project Cardstock.xcodeproj -scheme Cardstock -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath "$PWD/.build/MCPProbe" \
  CARDSTOCK_BUNDLE_ID=com.maxwiseman.Cardstock.MCPProbe \
  CODE_SIGN_IDENTITY=- CODE_SIGN_ENTITLEMENTS= DEVELOPMENT_TEAM= build
app="$PWD/.build/MCPProbe/Build/Products/Debug/Cardstock.app"
open -n "$app"
# Wait for the example decks to appear.
python3 script/test_sandbox_mcp.py "$app"
```
