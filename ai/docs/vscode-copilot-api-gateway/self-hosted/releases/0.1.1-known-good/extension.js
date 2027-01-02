'use strict';

const vscode = require('vscode');
const crypto = require('node:crypto');
const { createGateway, isLoopbackHost } = require('./src/gateway');
const { createVscodeModelSource } = require('./src/vscodeLm');

const SECRET_KEY = 'localCopilotGateway.apiKey';
let gateway = null;
let statusBar = null;
let output = null;
let extensionContext = null;
let panelRefresh = null;

function cfg() {
  return vscode.workspace.getConfiguration('localCopilotGateway');
}

function log(message) {
  if (output) output.appendLine(`[${new Date().toISOString()}] ${message}`);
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
    statusBar.tooltip = `Local Copilot Gateway listening on http://${host}:${port}/v1 — click for status`;
  } else {
    statusBar.text = '$(circle-slash) Copilot Gateway off';
    statusBar.tooltip = 'Local Copilot Gateway is stopped — click to start';
  }
  statusBar.show();
  if (panelRefresh) panelRefresh.fire();
}

class GatewayPanelProvider {
  constructor() {
    this._onDidChangeTreeData = new vscode.EventEmitter();
    this.onDidChangeTreeData = this._onDidChangeTreeData.event;
    panelRefresh = this._onDidChangeTreeData;
  }

  getTreeItem(item) {
    return item;
  }

  getChildren() {
    const config = readConfig();
    const item = (label, icon, command, description) => {
      const treeItem = new vscode.TreeItem(label, vscode.TreeItemCollapsibleState.None);
      treeItem.iconPath = new vscode.ThemeIcon(icon);
      if (description) treeItem.description = description;
      if (command) treeItem.command = { command, title: label };
      return treeItem;
    };
    const items = gateway
      ? [
          item(
            `Running on http://${gateway.config.host}:${gateway.config.port}/v1`,
            'pass-filled',
            'localCopilotGateway.status',
          ),
          item('Stop gateway', 'debug-stop', 'localCopilotGateway.stop'),
        ]
      : [
          item('Gateway stopped', 'circle-slash', 'localCopilotGateway.status', `port ${config.port}`),
          item('Start gateway', 'play', 'localCopilotGateway.start'),
        ];
    items.push(
      item('List models', 'list-unordered', 'localCopilotGateway.listModels'),
      item('Copy API key', 'key', 'localCopilotGateway.copyApiKey'),
      item('Rotate API key', 'refresh', 'localCopilotGateway.rotateApiKey'),
      item(
        'Auto start on VS Code launch',
        config.autoStart ? 'check' : 'circle-outline',
        'localCopilotGateway.toggleAutoStart',
        config.autoStart ? 'on' : 'off',
      ),
    );
    return items;
  }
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
  context.subscriptions.push(
    vscode.window.registerTreeDataProvider('localCopilotGateway.panel', new GatewayPanelProvider()),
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

  register('localCopilotGateway.toggleAutoStart', async () => {
    const next = !readConfig().autoStart;
    await cfg().update('autoStart', next, vscode.ConfigurationTarget.Global);
    if (panelRefresh) panelRefresh.fire();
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
