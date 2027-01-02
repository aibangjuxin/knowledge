'use strict';

const vscode = require('vscode');
const crypto = require('node:crypto');
const { createGateway, isLoopbackHost } = require('./src/gateway');
const { createVscodeModelSource } = require('./src/vscodeLm');
const { GatewayPanelProvider } = require('./src/panel');
const fs = require('node:fs');
const path = require('node:path');

const SECRET_KEY = 'localCopilotGateway.apiKey';
let gateway = null;
let statusBar = null;
let output = null;
let extensionContext = null;
let panelProvider = null;
let lastModels = [];

function cfg() {
  return vscode.workspace.getConfiguration('localCopilotGateway');
}

function log(message) {
  const line = `[${new Date().toISOString()}] ${message}`;
  if (output) output.appendLine(line);
  // Optional metadata-only audit log (never prompt content).
  try {
    if (extensionContext && cfg().get('auditLog', false)) {
      const dir = extensionContext.globalStorageUri.fsPath;
      fs.mkdirSync(dir, { recursive: true });
      fs.appendFileSync(path.join(dir, 'audit.log'), line + '\n');
    }
  } catch {
    // Audit logging must never break the gateway.
  }
}

function readConfig() {
  const c = cfg();
  return {
    host: c.get('host', '127.0.0.1'),
    port: c.get('port', 3030),
    vendor: c.get('vendor', 'copilot'),
    defaultModel: c.get('defaultModel', ''),
    modelAliases: c.get('modelAliases', {}),
    allowedHosts: c.get('allowedHosts', []),
    allowedOrigins: c.get('allowedOrigins', []),
    rateLimitPerMinute: c.get('rateLimitPerMinute', 300),
    maxConcurrentRequests: c.get('maxConcurrentRequests', 4),
    maxPayloadBytes: Math.round(c.get('maxPayloadMb', 32) * 1024 * 1024),
    requestTimeoutMs: c.get('requestTimeoutSeconds', 600) * 1000,
    authMode: c.get('authMode', 'secret'),
    settingsApiKey: c.get('apiKey', ''),
    allowNonLoopback: c.get('allowNonLoopback', false),
    autoStart: c.get('autoStart', false),
    version: '0.2.0',
  };
}

async function ensureSecretKey(rotate = false) {
  let key = rotate ? '' : await extensionContext.secrets.get(SECRET_KEY);
  if (!key) {
    key = crypto.randomBytes(32).toString('hex');
    await extensionContext.secrets.store(SECRET_KEY, key);
  }
  return key;
}

async function getApiKey() {
  const config = readConfig();
  if (config.authMode === 'none') return '';
  if (config.authMode === 'settings') return config.settingsApiKey || '';
  return ensureSecretKey(false);
}

function updateStatusBar() {
  if (!statusBar) return;
  if (gateway) {
    const { host, port } = gateway.config;
    statusBar.text = `$(plug) Copilot Gateway :${port}`;
    statusBar.backgroundColor = new vscode.ThemeColor('statusBarItem.prominentBackground');
    statusBar.tooltip = `Local Copilot Gateway listening on http://${host}:${port}/v1 — click for status`;
  } else {
    statusBar.text = '$(circle-slash) Copilot Gateway off';
    statusBar.backgroundColor = undefined;
    statusBar.tooltip = 'Local Copilot Gateway is stopped — click to start';
  }
  statusBar.show();
  refreshPanel();
}

function refreshPanel() {
  if (panelProvider) panelProvider.refresh();
}

function panelState() {
  const config = readConfig();
  return {
    running: Boolean(gateway),
    host: gateway ? gateway.config.host : config.host,
    port: gateway ? gateway.config.port : config.port,
    vendor: config.vendor,
    authMode: config.authMode,
    autoStart: config.autoStart,
    models: lastModels.map((m) => ({
      id: m.id,
      name: m.name,
      family: m.family,
      maxInputTokens: m.maxInputTokens,
    })),
    stats: gateway ? gateway.getStats() : null,
  };
}

async function startGateway({ userInitiated = true } = {}) {
  if (gateway) {
    if (userInitiated) {
      vscode.window.showInformationMessage(
        `Local Copilot Gateway already running on http://${gateway.config.host}:${gateway.config.port}/v1`,
      );
    }
    return gateway;
  }
  const config = readConfig();
  if (!isLoopbackHost(config.host) && !config.allowNonLoopback) {
    throw new Error(
      `refusing to bind non-loopback host ${config.host}. ` +
        'Set localCopilotGateway.allowNonLoopback=true only if you really mean to expose this beyond this machine.',
    );
  }

  const candidate = createGateway({
    selectModels: createVscodeModelSource(vscode, { vendor: config.vendor }),
    getApiKey,
    config,
    log,
  });

  // Trigger model discovery (and the one-time Copilot consent dialog)
  // from this user-initiated command, not silently on activation.
  // Failure here is reported but does not block listening: /v1/models
  // will keep returning the real error until sign-in/consent is fixed.
  let modelCount = null;
  try {
    const models = await candidate.refreshModels();
    lastModels = models;
    modelCount = models.length;
    log(`models discovered: ${models.map((m) => m.id).join(', ') || '(none)'}`);
  } catch (err) {
    log(`model discovery failed: ${err && err.message}`);
    if (userInitiated) {
      vscode.window.showWarningMessage(
        `Copilot model discovery failed (${err && err.message}). ` +
          'Check VS Code is signed in to Copilot, then run "Local Copilot Gateway: List Models".',
      );
    }
  }

  try {
    await candidate.listen();
  } catch (err) {
    if (err && err.code === 'EADDRINUSE') {
      throw new Error(
        `port ${config.port} is already in use — the old gateway plugin or another VS Code window is probably still listening. ` +
          'Stop it first, or set localCopilotGateway.port to 3031 for a side-by-side test.',
      );
    }
    throw err;
  }

  gateway = candidate;
  updateStatusBar();
  log(`listening on http://${config.host}:${config.port}/v1 authMode=${config.authMode} vendor=${config.vendor || '(all)'}`);
  if (userInitiated) {
    vscode.window.showInformationMessage(
      `Local Copilot Gateway: http://${config.host}:${config.port}/v1` +
        (modelCount === null ? '' : ` (${modelCount} models)`),
    );
  }
  return gateway;
}

async function stopGateway() {
  if (!gateway) return;
  const { host, port } = gateway.config;
  await gateway.close();
  gateway = null;
  updateStatusBar();
  log(`stopped http://${host}:${port}/v1`);
}

async function showStatus() {
  if (!gateway) {
    const choice = await vscode.window.showInformationMessage(
      'Local Copilot Gateway is stopped.',
      'Start',
    );
    if (choice === 'Start') await startGateway();
    return;
  }
  const config = readConfig();
  let modelsLine = '';
  try {
    const models = await gateway.refreshModels();
    lastModels = models;
    modelsLine = models.length ? models.map((m) => m.id).join(', ') : '(none — check Copilot sign-in)';
  } catch (err) {
    modelsLine = `discovery failed: ${err && err.message}`;
  }
  output.show(true);
  log(`status: http://${gateway.config.host}:${gateway.config.port}/v1 authMode=${config.authMode}`);
  log(`models: ${modelsLine}`);
  vscode.window.showInformationMessage(
    `Local Copilot Gateway running on :${gateway.config.port}. Models: ${modelsLine}`,
  );
}

async function listModels() {
  const config = readConfig();
  const selectModels = createVscodeModelSource(vscode, { vendor: config.vendor });
  const models = await selectModels();
  lastModels = models;
  refreshPanel();
  output.show(true);
  if (!models.length) {
    log('no models: check Copilot sign-in, enterprise policy, and consent');
    vscode.window.showWarningMessage('No Copilot models visible to this extension. Check sign-in and consent.');
    return;
  }
  for (const m of models) {
    log(`model id=${m.id} name=${m.name} vendor=${m.vendor} family=${m.family} version=${m.version} maxInputTokens=${m.maxInputTokens}`);
  }
  vscode.window.showInformationMessage(`${models.length} models — see "Local Copilot Gateway" output.`);
}

function activate(context) {
  extensionContext = context;
  output = vscode.window.createOutputChannel('Local Copilot Gateway');
  statusBar = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Right, 90);
  statusBar.command = 'localCopilotGateway.status';
  context.subscriptions.push(output, statusBar, {
    dispose: () => {
      if (gateway) gateway.close();
    },
  });
  panelProvider = new GatewayPanelProvider({
    getState: panelState,
    onAction: async (action, message) => {
      const run = async (fn) => {
        try {
          await fn();
        } catch (err) {
          log(`panel action ${action} failed: ${err && err.message}`);
          vscode.window.showErrorMessage(`Local Copilot Gateway: ${err && err.message}`);
        }
      };
      if (action === 'start') return run(() => startGateway());
      if (action === 'stop') return run(async () => { await stopGateway(); });
      if (action === 'refresh') return run(async () => { await listModels(); });
      if (action === 'copyKey') return run(() => vscode.commands.executeCommand('localCopilotGateway.copyApiKey'));
      if (action === 'rotateKey') return run(() => vscode.commands.executeCommand('localCopilotGateway.rotateApiKey'));
      if (action === 'toggleAutoStart') return run(() => vscode.commands.executeCommand('localCopilotGateway.toggleAutoStart'));
      if (action === 'copyOpencode') return run(() => vscode.commands.executeCommand('localCopilotGateway.copyOpencodeConfig'));
      if (action === 'testConnection') return run(() => vscode.commands.executeCommand('localCopilotGateway.testConnection'));
      if (action === 'copyEndpoint') {
        const config = readConfig();
        const port = gateway ? gateway.config.port : config.port;
        await vscode.env.clipboard.writeText(`http://127.0.0.1:${port}/v1`);
        vscode.window.showInformationMessage('Gateway endpoint copied.');
        return undefined;
      }
      if (action === 'copyModel' && message.modelId) {
        await vscode.env.clipboard.writeText(String(message.modelId));
        vscode.window.showInformationMessage(`Model id copied: ${message.modelId}`);
        return undefined;
      }
      if (action === 'openSettings') {
        return vscode.commands.executeCommand(
          'workbench.action.openSettings',
          'localCopilotGateway',
        );
      }
      return undefined;
    },
  });
  context.subscriptions.push(
    vscode.window.registerWebviewViewProvider('localCopilotGateway.panel', panelProvider),
  );
  updateStatusBar();
  log('extension activated. Gateway is stopped until you run "Local Copilot Gateway: Start" (or click Start in the sidebar).');

  const register = (id, fn) =>
    context.subscriptions.push(
      vscode.commands.registerCommand(id, async () => {
        try {
          await fn();
        } catch (err) {
          log(`command ${id} failed: ${err && err.message}`);
          vscode.window.showErrorMessage(`Local Copilot Gateway: ${err && err.message}`);
        }
      }),
    );

  register('localCopilotGateway.start', () => startGateway());
  register('localCopilotGateway.stop', async () => {
    await stopGateway();
    vscode.window.showInformationMessage('Local Copilot Gateway stopped.');
  });
  register('localCopilotGateway.status', showStatus);
  register('localCopilotGateway.listModels', listModels);
  register('localCopilotGateway.copyApiKey', async () => {
    const config = readConfig();
    if (config.authMode === 'none') {
      vscode.window.showWarningMessage('authMode is "none" — no API key is required (not recommended).');
      return;
    }
    const key = config.authMode === 'settings' ? config.settingsApiKey : await ensureSecretKey(false);
    if (!key) {
      vscode.window.showWarningMessage('No API key configured. Set localCopilotGateway.apiKey or switch authMode to "secret".');
      return;
    }
    await vscode.env.clipboard.writeText(key);
    vscode.window.showInformationMessage(
      'Gateway API key copied. Put it in your shell env (e.g. LOCAL_COPILOT_GATEWAY_KEY), not in a committed config file.',
    );
  });
  register('localCopilotGateway.rotateApiKey', async () => {
    await ensureSecretKey(true);
    vscode.window.showInformationMessage(
      'Gateway API key rotated. Run "Copy API Key" and update your shell env; old key stops working immediately.',
    );
  });

  register('localCopilotGateway.copyOpencodeConfig', async () => {
    const config = readConfig();
    const port = gateway ? gateway.config.port : config.port;
    if (!lastModels.length) {
      const selectModels = createVscodeModelSource(vscode, { vendor: config.vendor });
      lastModels = await selectModels();
    }
    const model = lastModels[0];
    if (!model) throw new Error('no models discovered yet — start the gateway first');
    const picked = await vscode.window.showQuickPick(
      lastModels.map((m) => ({ label: m.id, description: m.family || '', model: m })),
      { placeHolder: 'Pick the model to put in the opencode config' },
    );
    const chosen = picked ? picked.model : model;
    const snippet = {
      $schema: 'https://opencode.ai/config.json',
      provider: {
        'local-copilot': {
          npm: '@ai-sdk/openai-compatible',
          name: 'Copilot via local VS Code gateway',
          options: {
            baseURL: `http://127.0.0.1:${port}/v1`,
            apiKey: '{env:LOCAL_COPILOT_GATEWAY_KEY}',
          },
          models: {
            [chosen.id]: {
              name: chosen.name || chosen.id,
              tool_call: true,
              limit: { context: chosen.maxInputTokens || 128000, output: 16384 },
              modalities: { input: ['text'], output: ['text'] },
            },
          },
        },
      },
    };
    await vscode.env.clipboard.writeText(JSON.stringify(snippet, null, 2));
    vscode.window.showInformationMessage(
      `opencode config for ${chosen.id} copied. Merge it into opencode.json and export LOCAL_COPILOT_GATEWAY_KEY.`,
    );
  });

  register('localCopilotGateway.testConnection', async () => {
    const config = readConfig();
    const selectModels = createVscodeModelSource(vscode, { vendor: config.vendor });
    const models = await selectModels();
    lastModels = models;
    refreshPanel();
    if (!models.length) throw new Error('no models visible — check Copilot sign-in and consent');
    const model = models[0];
    const started = Date.now();
    let reply = '';
    for await (const event of model.send({
      messages: [{ role: 'user', parts: [{ type: 'text', value: 'Reply with exactly: pong' }] }],
      tools: [],
      toolMode: undefined,
      signal: undefined,
    })) {
      if (event.type === 'text') reply += event.value;
    }
    log(`testConnection model=${model.id} ms=${Date.now() - started} reply=${reply.trim().slice(0, 80)}`);
    vscode.window.showInformationMessage(
      `Model ${model.id} replied in ${Date.now() - started} ms: ${reply.trim().slice(0, 80)}`,
    );
  });

  register('localCopilotGateway.toggleAutoStart', async () => {
    const next = !readConfig().autoStart;
    await cfg().update('autoStart', next, vscode.ConfigurationTarget.Global);
    refreshPanel();
    vscode.window.showInformationMessage(
      `Local Copilot Gateway autoStart ${next ? 'enabled' : 'disabled'}.` +
        (next ? ' It takes effect on next VS Code launch; consent must already be granted.' : ''),
    );
  });

  context.subscriptions.push(
    vscode.workspace.onDidChangeConfiguration(async (event) => {
      if (!event.affectsConfiguration('localCopilotGateway')) return;
      if (gateway) {
        log('configuration changed — restarting gateway');
        await stopGateway();
        try {
          await startGateway({ userInitiated: false });
        } catch (err) {
          log(`restart after config change failed: ${err && err.message}`);
          vscode.window.showErrorMessage(`Local Copilot Gateway restart failed: ${err && err.message}`);
        }
      }
    }),
  );

  if (readConfig().autoStart) {
    // Best effort only: first-ever use still needs a manual Start so the
    // Copilot consent dialog is user-initiated.
    startGateway({ userInitiated: false }).catch((err) => {
      log(`autoStart failed: ${err && err.message}. Run "Local Copilot Gateway: Start" manually once.`);
    });
  }
}

async function deactivate() {
  await stopGateway();
}

module.exports = { activate, deactivate };
