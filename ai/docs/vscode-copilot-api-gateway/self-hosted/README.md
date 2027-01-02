# Local Copilot Gateway — self-hosted replacement

A small, self-owned VS Code extension that exposes the Copilot models
already available in your VS Code — signed in with your (enterprise)
account, under your organisation's policy — as a local
OpenAI-compatible endpoint for opencode and similar tools.

Prebuilt package: [`extension/vscode-local-copilot-gateway-0.2.0.vsix`](extension/vscode-local-copilot-gateway-0.2.0.vsix)
(SHA-256 in `extension/vscode-local-copilot-gateway-0.2.0.vsix.sha256`).
Copy that one file to another computer and install it there; see
[Install on another computer](#install-on-another-computer).

> **Known-good version**: 0.1.1 was verified end to end against real
> enterprise models (chat + tool calling via curl/opencode) on
> 2027-01-02. Its source and `.vsix` are preserved untouched in
> `releases/0.1.1-known-good/`. If 0.2.0 misbehaves, roll back with
> `code --install-extension releases/0.1.1-known-good/vscode-local-copilot-gateway-0.1.1.vsix`
> and reload the window — settings and the API key are unaffected.

## Why we are doing this

Current state: on macOS inside the company, opencode already works by
calling the local service exposed by the third-party extension
`SuhaibBinYounis.github-copilot-api-vscode`
(https://github.com/suhaibbinyounis/github-copilot-api-vscode).
The enterprise Copilot models are already allowed and visible inside
VS Code; the only missing piece is exposing them as a local service
that an external agent can call.

The risk is not that the pattern is wrong — it demonstrably works.
The risk is depending on a third-party extension for it:

- **Supply chain**: the extension holds, in effect, the full power of
  your signed-in Copilot identity. Its updates arrive through the
  Marketplace on the author's schedule, not ours.
- **Audit**: it is roughly 13.7k lines of TypeScript including a
  Webview UI and telemetry. Auditing that to an internal standard is
  far more expensive than auditing a purpose-built replacement.
- **Policy**: if the company later bans that specific extension (or
  third-party extensions generally), the workflow breaks overnight
  with no fallback ready.

So the goal is a replacement we own end to end: small enough to audit
line by line, built and versioned by us, distributed as a `.vsix`
file through internal channels instead of the Marketplace.

## Core judgment: why a VS Code extension, not a Go/Rust service

The natural first idea is "write a small local service in Go or Rust
that exposes the models". That does not work, and the reason is where
the model entry point lives, not language capability:

- `vscode.lm.selectChatModels()` and `model.sendRequest()` are APIs
  that exist **inside the VS Code extension host process**. There is
  no official socket, IPC channel, or local port through which an
  external process can ask VS Code for a model.
- Consent is part of the design: Copilot models require user consent,
  implemented as an authentication dialog, and `selectChatModels`
  is expected to be called from a user-initiated action such as a
  command. That flow only exists inside an extension.
- Therefore "expose the service" can only happen inside an extension.
  Once the extension exists, everything else is protocol translation,
  which is small.

The alternatives, honestly assessed:

| Route | Gets enterprise Copilot models? | Cost / risk |
|---|---|---|
| **A. Self-written VS Code extension (this project)** | Yes, via the official `vscode.lm` API; inherits the signed-in account, enterprise policy, and model allowlist | VS Code must be running; first start needs a manual command to grant consent |
| B. Standalone Go/Rust service talking to the Copilot backend directly | Community projects do this by doing their own OAuth + token exchange against undocumented endpoints | We would custody credentials ourselves, adapt to enterprise (GHE) endpoints and policy ourselves, carry the highest ToS risk, and break whenever the undocumented interface changes. **Not acceptable as an internal baseline; not implemented here** |
| C. Go/Rust front proxy + thin extension bridge | Yes, but the extension still does the actual model call | Two processes, two auth layers, no benefit on a single machine. Only worth it later if central audit or a stable daemon becomes a requirement |
| D. Fork the third-party extension (MIT) | Yes | Inherits ~13.7k lines, the Webview UI, and telemetry; audit and supply-chain surface stay large |
| E. opencode's native GitHub Copilot provider | Yes, if company policy allows opencode to OAuth-login to Copilot/GHE directly | Zero development — but if the gateway pattern exists precisely because that route is blocked or the model list differs, this is not a replacement |

One boundary worth stating plainly: this project solves "the
third-party supply chain is not under our control". It does not solve
"the company bans all self-written extensions / local listening
ports" — if that happens, route A is banned too, and Go/Rust must not
be used to circumvent it; the remaining options are E or a company
AI gateway. Likewise, whether using Copilot programmatically from an
external agent is acceptable under company and GitHub terms still
needs company-side confirmation; owning the code does not change the
nature of the usage.

## Architecture

```
opencode ──HTTP/SSE──▶ 127.0.0.1:3030/v1 ──▶ this extension (extension host)
                                                  │ vscode.lm.selectChatModels()
                                                  ▼
                                       VS Code Copilot (your signed-in account)
```

- No Copilot token is read, stored, or forwarded by this extension.
  Identity, seat, enterprise policy, and the model allowlist are
  inherited from the account VS Code is signed in with.
- No telemetry. Logs contain model id / status / duration / tool
  count only, never prompt content.
- Plain JavaScript, zero runtime dependencies, ~1.1k lines:

```
extension/
  extension.js        activation, commands, status bar, SecretStorage, config restart
  src/gateway.js      HTTP server, routing, security gates, SSE, rate/concurrency limits
  src/protocol.js     OpenAI <-> normalized message/tool conversion (pure, unit-tested)
  src/vscodeLm.js     the only file that touches vscode.lm; never sees a token
  src/anthropic.js    Anthropic Messages <-> normalized conversion (pure, unit-tested)
  src/panel.js        sidebar Webview dashboard (CSP-locked, theme-aware)
  test/               node --test suite with a fake model
  examples/           opencode v1 / v2 config, VS Code settings snippet
  vscode-local-copilot-gateway-0.2.0.vsix   prebuilt installable package
```

## What it implements (scoped to what opencode actually needs)

opencode is a coding agent, not a chat box: every turn carries a
system prompt and tool definitions (read / edit / bash / …) and
expects structured `tool_calls` back, then feeds `tool` results in
again. A gateway without tool calling would let opencode chat but
not work, so the tool loop is implemented in full:

- `GET /health`, `GET /v1/models`, `GET /v1/models/{id}`
  (including `max_input_tokens`, so opencode can configure context)
- `POST /v1/chat/completions`, streaming (SSE) and non-streaming
- `system` / `developer` roles (the VS Code LM API has no system
  role; instructions are carried as a labelled first user message)
- assistant `tool_calls` and `tool` result round-trips
- `tool_choice`: `auto` / `none` / `required` / specific function
  (specific function = narrow the tool list + Required mode)
- Model matching: exact id → configured alias → name → family.
  Unknown models fail with HTTP 404 listing the available ids;
  the gateway never silently substitutes a different model.
- Usage counts via `model.countTokens` (the LM API returns no usage
  object), falling back to a character estimate. opencode's context
  compaction depends on these numbers, so they are never zero-filled.
- `POST /v1/messages` (Anthropic Messages shape, streaming + tool
  use) for Anthropic-style clients, plus `GET /v1/usage`,
  `GET /v1/status`, and `GET /openapi.json`.
- In-memory usage statistics (requests / tool calls / errors /
  latency / per-model counts; no prompt content), shown in the
  sidebar dashboard and at `/v1/usage`. Optional metadata-only
  audit log file (`localCopilotGateway.auditLog`, default off).
- Upstream error mapping: quota → 429, consent/permission → 403,
  model unavailable → 404, instead of a blanket 502.
- Commands: Start / Stop / Status / List Models / Copy API Key /
  Rotate API Key / Copy opencode Config / Test Model Connection,
  plus an activity-bar icon with a Webview dashboard panel (status
  card, usage stats, model list with copy-id, access actions,
  auto-start toggle) and a status-bar item.

Security gates, in request order: loopback-only bind by default
(non-loopback requires an explicit `allowNonLoopback` setting),
Host allowlist (DNS-rebinding guard), browser-Origin rejection,
Bearer API key (generated and stored in VS Code SecretStorage by
default, not in `settings.json`), rate limit, concurrency limit,
payload limit (32 MiB default — coding-agent contexts far exceed the
old plugin's 1 MiB default), request timeout, and upstream
cancellation when the client disconnects.

Not implemented (opencode does not need them; add only on demand):
OpenAI Responses, Gemini, embeddings,
exposing VS Code's built-in tools, Webview panel, Realtime WebSocket.
Image input is forwarded only for `data:` URLs (remote URLs are never
fetched) and depends on the VS Code version's image-part API; the
example opencode configs declare text input only.

## Build the .vsix package

A `.vsix` is the standard installable package format for VS Code
extensions — a zip containing the extension manifest and code. Build
it once, then install that same file anywhere.

Prerequisites: Node.js and npm on the build machine. Nothing else;
the extension has zero runtime dependencies, and the only
devDependency is `@vscode/vsce`, Microsoft's packaging tool.

```bash
cd /Users/lex/git/knowledge/ai/docs/vscode-copilot-api-gateway/self-hosted/extension

npm test            # protocol + gateway tests against a fake model (7 tests)
npm install         # installs @vscode/vsce only (devDependency)
npm run package     # runs: vsce package --no-dependencies
```

Output:

```
vscode-local-copilot-gateway-0.2.0.vsix   (~16 KB, 9 files)
```

Verify what went into the package before distributing it:

```bash
unzip -l vscode-local-copilot-gateway-0.2.0.vsix
shasum -a 256 vscode-local-copilot-gateway-0.2.0.vsix
```

The package should contain only `extension.js`, `package.json`,
`readme.md`, `LICENSE.txt`, and `src/{gateway,protocol,vscodeLm}.js`
(tests and examples are excluded via `.vscodeignore`). Because the
code is plain JavaScript with no native modules, **the same `.vsix`
installs on macOS, Windows, and Linux** — build once, distribute
everywhere. `npm install` also creates `node_modules/` and
`package-lock.json` on the build machine; those are build tooling
only and are not part of the package or needed at runtime.

To release a new version: bump `version` in `package.json`, rebuild,
and distribute the new file. The version in the filename is how
recipients (and `code --list-extensions`) tell builds apart.

## Install on another computer

Prerequisites on the target machine: VS Code ≥ 1.95, signed in to
GitHub Copilot (enterprise account) with the models visible in
VS Code chat. That sign-in is the whole credential story — the
extension itself carries no token and no account configuration.

Copy `vscode-local-copilot-gateway-0.2.0.vsix` to the machine
(internal file share, USB, `scp`, …), then either:

```bash
code --install-extension vscode-local-copilot-gateway-0.2.0.vsix
```

or in the VS Code UI: Extensions view → `…` menu →
**Install from VSIX…** → pick the file.

Notes for a fresh machine:

- Settings and the API key do **not** travel with the package. Each
  machine generates its own gateway key on first start
  (`Local Copilot Gateway: Copy API Key`), which is what you want:
  revoking one machine never affects another.
- First start must be manual — run `Local Copilot Gateway: Start`
  from the Command Palette and approve the Copilot consent dialog.
  Only after that does `autoStart` make sense.
- Internal distribution is just file distribution: put the `.vsix`
  (and its `.sha256`) in the internal repo/share; colleagues install
  the pinned version, no Marketplace involved.

## First run and opencode configuration

1. Set the port in VS Code settings. For a side-by-side test next to
   the old plugin (which keeps 3030), use 3031 first
   (see `extension/examples/vscode-settings.jsonc`):

   ```jsonc
   {
     "localCopilotGateway.port": 3031,
     "localCopilotGateway.host": "127.0.0.1",
     "localCopilotGateway.vendor": "copilot",
     "localCopilotGateway.authMode": "secret",
     "localCopilotGateway.autoStart": false
   }
   ```

2. Click the plug icon in the activity bar (left sidebar) →
   **Start gateway**, or Command Palette →
   `Local Copilot Gateway: Start`; approve the consent dialog.
   The panel then shows `Running on http://127.0.0.1:<port>/v1`.
   Note the gateway does not run just because the extension is
   installed: until you start it (or enable auto-start after consent
   is granted), the panel shows `Gateway stopped` and nothing
   listens on the port.
3. Command Palette → `Local Copilot Gateway: Copy API Key`, then in
   your shell (never in a committed config file):

   ```bash
   export LOCAL_COPILOT_GATEWAY_KEY='<paste>'
   ```

4. Check the model list and compare it with the old plugin's 3030 —
   the enterprise models should match one for one:

   ```bash
   curl -s http://127.0.0.1:3031/v1/models \
     -H "Authorization: Bearer $LOCAL_COPILOT_GATEWAY_KEY" \
     | jq '.data[] | {id, max_input_tokens}'
   ```

5. Smoke-test chat, then point opencode at it. Config examples for
   both opencode config generations are in `extension/examples/`
   (`opencode-v1.jsonc`: `provider` + `@ai-sdk/openai-compatible`;
   `opencode-v2.jsonc`: `providers` +
   `@opencode/ai/providers/openai-compatible`). Replace the model id
   and `limit.context` with the real values from step 4, and make
   sure tool calling is declared (`tool_call: true` on v1,
   `capabilities.tools: true` on v2) — without that declaration
   opencode will not send tools and the agent cannot act.

## Migration from the third-party plugin

1. **Parallel run**: old plugin on 3030, this extension on 3031,
   opencode baseURL pointed at 3031 in a test repo.
2. **Verify the tool loop**, not just chat: give opencode a small
   task that requires reading and editing a file. Text-only replies
   with no tool calls mean the loop is not closed — check the
   tool-calling declaration and the model id first.
3. **Cut over**: disable/uninstall the old plugin, set this
   extension's port back to 3030 and opencode's baseURL back to
   3030. From opencode's perspective nothing else changes.
4. **Rollback** at any point before uninstalling the old plugin:
   point opencode's baseURL back to 3030.

## Known limitations

- VS Code closed = port gone. Multiple VS Code windows running the
  extension will fight over the port; the error message says so —
  close extra windows or change the port.
- Model ids drift across VS Code / Copilot versions with no stable
  contract. Use `localCopilotGateway.modelAliases` to give opencode
  a stable name and fix drift in exactly one place.
- Sampling parameters (`temperature`, `top_p`, `max_tokens`, …) are
  not forwarded; the LM API has no stable fields for them, and
  stuffing them into `modelOptions` risks provider rejection.
  opencode variants that rely on them will have reduced effect.
- Quota is charged to your Copilot seat; concurrent tools compete
  for it. Defaults: max 4 concurrent requests, 300 requests/minute —
  tune to company policy.
- Real-model verification status: **done** (2027-01-02). The fake-model
  test suite still covers streaming tool calls, auth, Origin rejection and
  unknown model, but the real enterprise models were also exercised against
  this extension (v0.2.0) on 127.0.0.1:3030: auth (both `x-api-key` and
  `Bearer`), chat completions, tool calling **including the full tool-result
  round trip**, SSE streaming (text and tool calls), the Anthropic
  `/v1/messages` shape, `/v1/models`, `/v1/usage`, and Origin rejection.
  See [`test.md`](test.md) for the transcripts.
- The extension currently serves only `/health`, `/v1/models`,
  `/v1/models/{id}`, `/v1/chat/completions`, `/v1/messages`, `/v1/usage`,
  `/v1/status` and `/openapi.json`. The third-party plugin additionally
  exposed `/v1/responses`, `/v1/tokenize`, `/v1/tools` and the Gemini
  `/v1beta/*` shape; add them here only if a consumer needs them.
- `gpt-4o-mini` is served with `max_input_tokens: 12078` (the seat's real
  allowance, not OpenAI's 128k). Set opencode's `limit.context` from
  `/v1/models`, not from the model's public spec.
- `/v1/usage` counts requests but always reports `promptTokens: 0` /
  `completionTokens: 0` — the Language Model API does not return token
  usage. Per-response `usage` is the only token source.

## References

- Third-party plugin being replaced (MIT):
  https://github.com/suhaibbinyounis/github-copilot-api-vscode
- VS Code Language Model API:
  https://code.visualstudio.com/api/extension-guides/language-model
- opencode providers: https://opencode.ai/docs/providers
- Prior feasibility notes: `../01-plugin-anatomy.md`,
  `../02-self-build-feasibility.md`,
  `../03-option-comparison-and-integration.md`
