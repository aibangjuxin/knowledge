'use strict';

/**
 * Sidebar dashboard (Webview). Renders gateway state pushed from
 * extension.js and sends button actions back as messages.
 * No external resources; CSP-locked; theme-aware via VS Code CSS vars.
 */

function nonce() {
  const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
  let out = '';
  for (let i = 0; i < 32; i += 1) out += chars[Math.floor(Math.random() * chars.length)];
  return out;
}

function html(webview) {
  const n = nonce();
  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'nonce-${n}';">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<style>
  body { font-family: var(--vscode-font-family); color: var(--vscode-foreground);
         padding: 12px; font-size: var(--vscode-font-size); }
  .card { background: var(--vscode-editorWidget-background);
          border: 1px solid var(--vscode-editorWidget-border);
          border-radius: 8px; padding: 12px; margin-bottom: 10px; }
  .status { display: flex; align-items: center; gap: 8px; font-weight: 600; }
  .dot { width: 10px; height: 10px; border-radius: 50%; flex: none; }
  .dot.on { background: var(--vscode-testing-iconPassed, #3fb950); }
  .dot.off { background: var(--vscode-descriptionForeground); }
  .endpoint { font-family: var(--vscode-editor-font-family); font-size: 0.92em;
              color: var(--vscode-descriptionForeground); word-break: break-all; margin-top: 6px; }
  .row { display: flex; gap: 6px; flex-wrap: wrap; margin-top: 10px; }
  button { background: var(--vscode-button-background); color: var(--vscode-button-foreground);
           border: none; border-radius: 4px; padding: 5px 10px; cursor: pointer; }
  button:hover { background: var(--vscode-button-hoverBackground); }
  button.secondary { background: var(--vscode-button-secondaryBackground);
                     color: var(--vscode-button-secondaryForeground); }
  button.secondary:hover { background: var(--vscode-button-secondaryHoverBackground); }
  h3 { margin: 0 0 8px; font-size: 0.95em; text-transform: uppercase;
       letter-spacing: 0.04em; color: var(--vscode-descriptionForeground); }
  .grid { display: grid; grid-template-columns: 1fr 1fr; gap: 6px 12px; }
  .grid .k { color: var(--vscode-descriptionForeground); }
  .grid .v { text-align: right; font-variant-numeric: tabular-nums; }
  .model { display: flex; justify-content: space-between; align-items: center;
           padding: 5px 0; border-top: 1px solid var(--vscode-editorWidget-border); }
  .model:first-of-type { border-top: none; }
  .model .id { font-family: var(--vscode-editor-font-family); font-size: 0.92em; word-break: break-all; }
  .model .meta { color: var(--vscode-descriptionForeground); font-size: 0.85em; white-space: nowrap; margin-left: 8px; }
  .model button { padding: 2px 7px; font-size: 0.85em; flex: none; }
  .muted { color: var(--vscode-descriptionForeground); }
</style>
</head>
<body>
  <div class="card">
    <div class="status"><span id="dot" class="dot off"></span><span id="statusText">Gateway stopped</span></div>
    <div class="endpoint" id="endpoint"></div>
    <div class="row">
      <button id="startStop">Start gateway</button>
      <button class="secondary" data-action="testConnection">Test model</button>
      <button class="secondary" data-action="refresh">Refresh</button>
    </div>
  </div>

  <div class="card">
    <h3>Usage (this session)</h3>
    <div class="grid">
      <span class="k">Requests</span><span class="v" id="stRequests">0</span>
      <span class="k">Tool calls</span><span class="v" id="stTools">0</span>
      <span class="k">Errors</span><span class="v" id="stErrors">0</span>
      <span class="k">Avg latency</span><span class="v" id="stLatency">–</span>
      <span class="k">Uptime</span><span class="v" id="stUptime">–</span>
      <span class="k">Last model</span><span class="v" id="stLastModel">–</span>
    </div>
  </div>

  <div class="card">
    <h3>Models</h3>
    <div id="models"><span class="muted">Start the gateway or click Refresh to discover models.</span></div>
  </div>

  <div class="card">
    <h3>Access</h3>
    <div class="row" style="margin-top:0">
      <button class="secondary" data-action="copyKey">Copy API key</button>
      <button class="secondary" data-action="rotateKey">Rotate key</button>
      <button class="secondary" data-action="copyEndpoint">Copy endpoint</button>
      <button class="secondary" data-action="copyOpencode">Copy opencode config</button>
    </div>
    <div class="row">
      <button class="secondary" data-action="toggleAutoStart" id="autoStartBtn">Auto start: off</button>
      <button class="secondary" data-action="openSettings">Settings</button>
    </div>
    <p class="muted" id="authLine" style="margin:10px 0 0"></p>
  </div>

<script nonce="${n}">
  const vscode = acquireVsCodeApi();
  const $ = (id) => document.getElementById(id);
  let running = false;

  function fmtUptime(sec) {
    if (!sec && sec !== 0) return '–';
    if (sec < 60) return sec + 's';
    if (sec < 3600) return Math.floor(sec / 60) + 'm ' + (sec % 60) + 's';
    return Math.floor(sec / 3600) + 'h ' + Math.floor((sec % 3600) / 60) + 'm';
  }

  function render(state) {
    running = state.running;
    $('dot').className = 'dot ' + (running ? 'on' : 'off');
    $('statusText').textContent = running ? 'Running' : 'Gateway stopped';
    $('endpoint').textContent = 'http://' + state.host + ':' + state.port + '/v1';
    $('startStop').textContent = running ? 'Stop gateway' : 'Start gateway';
    const st = state.stats || {};
    $('stRequests').textContent = st.requests || 0;
    $('stTools').textContent = st.toolCalls || 0;
    $('stErrors').textContent = st.errors || 0;
    $('stLatency').textContent = st.requests ? st.avgLatencyMs + ' ms' : '–';
    $('stUptime').textContent = running ? fmtUptime(st.uptimeSeconds) : '–';
    $('stLastModel').textContent = st.lastModel || '–';
    $('autoStartBtn').textContent = 'Auto start: ' + (state.autoStart ? 'on' : 'off');
    $('authLine').textContent = state.authMode === 'none'
      ? 'Auth is OFF — any local process can use your Copilot seat.'
      : 'Auth: Bearer key (' + state.authMode + '), vendor: ' + (state.vendor || 'all');
    const box = $('models');
    box.innerHTML = '';
    if (!state.models || !state.models.length) {
      box.innerHTML = '<span class="muted">No models discovered yet. Start the gateway (consent dialog) or click Refresh.</span>';
    } else {
      for (const m of state.models) {
        const row = document.createElement('div');
        row.className = 'model';
        const left = document.createElement('span');
        const id = document.createElement('span');
        id.className = 'id'; id.textContent = m.id;
        const meta = document.createElement('span');
        meta.className = 'meta';
        meta.textContent = m.maxInputTokens ? Math.round(m.maxInputTokens / 1000) + 'k ctx' : '';
        left.append(id, meta);
        const btn = document.createElement('button');
        btn.className = 'secondary'; btn.textContent = 'Copy id';
        btn.addEventListener('click', () => vscode.postMessage({ action: 'copyModel', modelId: m.id }));
        row.append(left, btn);
        box.append(row);
      }
    }
  }

  $('startStop').addEventListener('click', () =>
    vscode.postMessage({ action: running ? 'stop' : 'start' }));
  document.querySelectorAll('[data-action]').forEach((btn) =>
    btn.addEventListener('click', () => vscode.postMessage({ action: btn.dataset.action })));
  window.addEventListener('message', (event) => {
    if (event.data && event.data.type === 'state') render(event.data.state);
  });
  vscode.postMessage({ action: 'ready' });
</script>
</body>
</html>`;
}

class GatewayPanelProvider {
  constructor({ getState, onAction }) {
    this.getState = getState;
    this.onAction = onAction;
    this.view = null;
  }

  resolveWebviewView(view) {
    this.view = view;
    view.webview.options = { enableScripts: true };
    view.webview.html = html(view.webview);
    view.webview.onDidReceiveMessage(async (message) => {
      if (!message || !message.action) return;
      if (message.action === 'ready') {
        this.refresh();
        return;
      }
      await this.onAction(message.action, message);
      this.refresh();
    });
    view.onDidChangeVisibility(() => {
      if (view.visible) this.refresh();
    });
  }

  refresh() {
    if (this.view) {
      this.view.webview.postMessage({ type: 'state', state: this.getState() });
    }
  }
}

module.exports = { GatewayPanelProvider };
