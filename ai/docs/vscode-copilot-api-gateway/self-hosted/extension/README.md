# Local Copilot Gateway (self-hosted)

Exposes the Copilot models already available in this VS Code — signed
in with your (enterprise) account, under your organisation's policy —
as a local OpenAI-compatible endpoint for opencode and similar tools.
Built to replace the third-party `github-copilot-api-vscode` plugin
with a small, self-owned, auditable equivalent distributed as a
`.vsix` file instead of through the Marketplace.

```
opencode ──HTTP/SSE──▶ 127.0.0.1:3030/v1 ──▶ this extension (extension host)
                                                  │ vscode.lm.selectChatModels()
                                                  ▼
                                       VS Code Copilot (your signed-in account)
```

Why an extension and not a standalone Go/Rust service:
`vscode.lm` exists only inside the VS Code extension host process —
there is no official socket/IPC for external processes to request a
model, and Copilot consent is a user-initiated dialog inside VS Code.
A standalone service would have to custody OAuth credentials and
call undocumented Copilot backend endpoints, which is exactly the
risk this project avoids.

## Properties

- No Copilot token is read, stored, or forwarded. Identity, seat,
  enterprise policy, and the model allowlist are inherited from the
  account VS Code is signed in with.
- No telemetry. Logs contain model id / status / duration / tool
  count only, never prompt content.
- Plain JavaScript, zero runtime dependencies. The same `.vsix`
  installs on macOS, Windows, and Linux.
- Endpoints: `GET /health`, `GET /v1/models`, `GET /v1/models/{id}`,
  `POST /v1/chat/completions` (OpenAI shape) and `POST /v1/messages`
  (Anthropic shape), both streaming + full tool calling loop;
  `GET /v1/usage`, `GET /v1/status`, `GET /openapi.json`.
- Sidebar dashboard: status, session usage stats, model list,
  copy endpoint / API key / opencode config, auto-start toggle.
- Auth: generated Bearer key in VS Code SecretStorage by default
  (`Local Copilot Gateway: Copy API Key`); each machine gets its own.
- Loopback-only bind by default; Host/Origin checks, rate limit,
  concurrency limit, payload limit, client-disconnect cancellation.

## Build and install

```bash
npm test            # tests against a fake model
npm install         # installs @vscode/vsce (devDependency only)
npm run package     # produces vscode-local-copilot-gateway-<version>.vsix
code --install-extension vscode-local-copilot-gateway-0.2.0.vsix
```

On another computer, copy the `.vsix` file over and run the same
`code --install-extension …` command (or Extensions view → `…` →
Install from VSIX…). Prerequisites there: VS Code ≥ 1.95 signed in
to Copilot. Settings and the API key do not travel with the package;
run `Local Copilot Gateway: Start` once manually to grant Copilot
consent, then copy the machine's own key for your client config.

Full rationale, security model, opencode configuration, and the
parallel-run migration from the third-party plugin are documented in
`../README.md`.
