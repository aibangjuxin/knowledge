'use strict';

const http = require('node:http');
const crypto = require('node:crypto');
const {
  convertMessages,
  convertTools,
  pickModel,
  completionId,
  chunk,
  estimateTokens,
  messagesToPlainText,
} = require('./protocol');

const DEFAULTS = {
  host: '127.0.0.1',
  port: 3030,
  defaultModel: '',
  modelAliases: {},
  allowedHosts: [],
  allowedOrigins: [],
  rateLimitPerMinute: 300,
  maxConcurrentRequests: 4,
  maxPayloadBytes: 32 * 1024 * 1024,
  requestTimeoutMs: 600000,
  modelCacheMs: 15000,
  countUsage: true,
};

function isLoopbackHost(host) {
  return ['127.0.0.1', 'localhost', '::1', '[::1]'].includes(String(host).toLowerCase());
}

function timingSafeEqualString(a, b) {
  const ba = Buffer.from(String(a));
  const bb = Buffer.from(String(b));
  if (ba.length !== bb.length) return false;
  return crypto.timingSafeEqual(ba, bb);
}

function sendJson(res, status, body) {
  const payload = JSON.stringify(body);
  res.writeHead(status, {
    'Content-Type': 'application/json',
    'Content-Length': Buffer.byteLength(payload),
  });
  res.end(payload);
}

function sendError(res, status, message, code) {
  sendJson(res, status, {
    error: { message, type: 'gateway_error', param: null, code: code || null },
  });
}

function readBody(req, maxBytes) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on('data', (chunkBuf) => {
      size += chunkBuf.length;
      if (size > maxBytes) {
        reject(Object.assign(new Error(`request body exceeds ${maxBytes} bytes`), { status: 413 }));
        req.destroy();
        return;
      }
      chunks.push(chunkBuf);
    });
    req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
    req.on('error', reject);
  });
}

/**
 * createGateway({ selectModels, getApiKey, config, log })
 * selectModels: async () => NormalizedModel[]
 * NormalizedModel: { id, name, vendor, family, version, maxInputTokens,
 *   send({messages, tools, toolMode, signal}) -> AsyncIterable<
 *     {type:'text',value} | {type:'reasoning',value} |
 *     {type:'tool_call',callId,name,input}>,
 *   countPromptTokens?(messages) -> Promise<number>,
 *   countTextTokens?(text) -> Promise<number> }
 * getApiKey: async () => string ('' disables auth)
 */
function createGateway({ selectModels, getApiKey, config = {}, log = () => {} }) {
  const cfg = { ...DEFAULTS, ...config };
  let modelCache = { at: 0, models: null };
  let active = 0;
  const requestTimes = [];

  async function models(force = false) {
    const now = Date.now();
    if (!force && modelCache.models && now - modelCache.at < cfg.modelCacheMs) {
      return modelCache.models;
    }
    const fresh = await selectModels();
    modelCache = { at: now, models: fresh };
    return fresh;
  }

  function hostAllowed(req) {
    const host = String(req.headers.host || '').toLowerCase();
    if (!host) return false;
    const allowed = new Set([
      `127.0.0.1:${cfg.port}`,
      `localhost:${cfg.port}`,
      `[::1]:${cfg.port}`,
      ...cfg.allowedHosts.map((h) => String(h).toLowerCase()),
    ]);
    return allowed.has(host);
  }

  function originAllowed(req) {
    const origin = req.headers.origin;
    if (!origin) return true; // non-browser client (opencode, curl)
    return cfg.allowedOrigins.includes(origin);
  }

  async function authorized(req) {
    const key = getApiKey ? await getApiKey() : '';
    if (!key) return true;
    const header = String(req.headers.authorization || '');
    const bearer = header.startsWith('Bearer ') ? header.slice(7) : '';
    const presented = bearer || String(req.headers['x-api-key'] || '');
    return presented !== '' && timingSafeEqualString(presented, key);
  }

  function rateLimited() {
    if (!cfg.rateLimitPerMinute) return false;
    const now = Date.now();
    while (requestTimes.length && now - requestTimes[0] > 60000) requestTimes.shift();
    if (requestTimes.length >= cfg.rateLimitPerMinute) return true;
    requestTimes.push(now);
    return false;
  }

  async function usageFor(model, lmMessages, completionText) {
    let promptTokens = estimateTokens(messagesToPlainText(lmMessages));
    let completionTokens = estimateTokens(completionText);
    if (cfg.countUsage) {
      try {
        if (model.countPromptTokens) {
          const counted = await model.countPromptTokens(lmMessages);
          if (Number.isFinite(counted) && counted > 0) promptTokens = counted;
        }
        if (model.countTextTokens && completionText) {
          const counted = await model.countTextTokens(completionText);
          if (Number.isFinite(counted) && counted > 0) completionTokens = counted;
        }
      } catch {
        // Usage is best-effort: VS Code LM API returns no usage object.
      }
    }
    return {
      prompt_tokens: promptTokens,
      completion_tokens: completionTokens,
      total_tokens: promptTokens + completionTokens,
    };
  }

  async function handleChat(req, res) {
    const contentType = String(req.headers['content-type'] || '');
    if (!contentType.includes('application/json')) {
      return sendError(res, 415, 'Content-Type must be application/json');
    }
    let body;
    try {
      body = JSON.parse(await readBody(req, cfg.maxPayloadBytes));
    } catch (err) {
      return sendError(res, err.status || 400, err.message || 'invalid JSON body');
    }

    let lmMessages;
    try {
      lmMessages = convertMessages(body.messages);
    } catch (err) {
      return sendError(res, err.status || 400, err.message);
    }
    const { tools, toolMode } = convertTools(body);

    const available = await models();
    if (!available.length) {
      return sendError(
        res,
        503,
        'no language models available: is VS Code signed in to Copilot and consent granted?',
        'no_models',
      );
    }
    const model = pickModel(available, body.model, cfg.modelAliases, cfg.defaultModel);
    if (!model) {
      return sendError(
        res,
        404,
        `model not found: ${body.model}. Available: ${available.map((m) => m.id).join(', ')}`,
        'model_not_found',
      );
    }

    if (active >= cfg.maxConcurrentRequests) {
      res.setHeader('Retry-After', '2');
      return sendError(res, 429, 'too many concurrent requests', 'concurrency_limit');
    }
    active += 1;
    const started = Date.now();
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(new Error('request timeout')), cfg.requestTimeoutMs);
    req.on('close', () => {
      if (!res.writableEnded) controller.abort(new Error('client disconnected'));
    });

    const id = completionId();
    const created = Math.floor(Date.now() / 1000);
    const stream = body.stream === true;
    const includeUsage = Boolean(body.stream_options && body.stream_options.include_usage);
    let text = '';
    let toolCallCount = 0;

    try {
      const events = model.send({ messages: lmMessages, tools, toolMode, signal: controller.signal });

      if (stream) {
        res.writeHead(200, {
          'Content-Type': 'text/event-stream',
          'Cache-Control': 'no-cache',
          Connection: 'keep-alive',
        });
        const write = (obj) => res.write(`data: ${JSON.stringify(obj)}\n\n`);
        write(chunk({ id, created, model: model.id, delta: { role: 'assistant', content: '' } }));
        for await (const event of events) {
          if (event.type === 'text' && event.value) {
            text += event.value;
            write(chunk({ id, created, model: model.id, delta: { content: event.value } }));
          } else if (event.type === 'reasoning' && event.value) {
            write(chunk({ id, created, model: model.id, delta: { reasoning_content: event.value } }));
          } else if (event.type === 'tool_call') {
            const args = JSON.stringify(event.input || {});
            text += args;
            write(
              chunk({
                id,
                created,
                model: model.id,
                delta: {
                  tool_calls: [
                    {
                      index: toolCallCount,
                      id: event.callId,
                      type: 'function',
                      function: { name: event.name, arguments: args },
                    },
                  ],
                },
              }),
            );
            toolCallCount += 1;
          }
        }
        const finishReason = toolCallCount ? 'tool_calls' : 'stop';
        write(chunk({ id, created, model: model.id, delta: {}, finishReason }));
        if (includeUsage) {
          const usage = await usageFor(model, lmMessages, text);
          write({ id, object: 'chat.completion.chunk', created, model: model.id, choices: [], usage });
        }
        res.write('data: [DONE]\n\n');
        res.end();
      } else {
        const toolCalls = [];
        for await (const event of events) {
          if (event.type === 'text' && event.value) text += event.value;
          else if (event.type === 'tool_call') {
            const args = JSON.stringify(event.input || {});
            text += args;
            toolCalls.push({
              id: event.callId,
              type: 'function',
              function: { name: event.name, arguments: args },
            });
          }
        }
        toolCallCount = toolCalls.length;
        const message = { role: 'assistant', content: text || null };
        if (toolCalls.length) message.tool_calls = toolCalls;
        sendJson(res, 200, {
          id,
          object: 'chat.completion',
          created,
          model: model.id,
          choices: [
            {
              index: 0,
              message,
              finish_reason: toolCalls.length ? 'tool_calls' : 'stop',
            },
          ],
          usage: await usageFor(model, lmMessages, text),
        });
      }
      log(`chat model=${model.id} stream=${stream} tools=${tools.length} tool_calls=${toolCallCount} ms=${Date.now() - started}`);
    } catch (err) {
      const aborted = controller.signal.aborted;
      log(`chat error model=${model.id} aborted=${aborted} message=${err && err.message}`);
      if (stream && res.headersSent) {
        if (!res.writableEnded) {
          res.write(`data: ${JSON.stringify({ error: { message: String(err.message || err), type: 'gateway_error' } })}\n\n`);
          res.write('data: [DONE]\n\n');
          res.end();
        }
      } else if (!res.headersSent) {
        sendError(res, aborted ? 499 : 502, String((err && err.message) || err), 'upstream_error');
      }
    } finally {
      clearTimeout(timer);
      active -= 1;
    }
  }

  const server = http.createServer(async (req, res) => {
    try {
      const url = new URL(req.url || '/', 'http://127.0.0.1');
      const path = url.pathname.replace(/\/+$/, '') || '/';

      if (!hostAllowed(req)) return sendError(res, 403, 'host not allowed');
      if (!originAllowed(req)) return sendError(res, 403, 'origin not allowed');

      if (req.method === 'GET' && (path === '/' || path === '/health')) {
        return sendJson(res, 200, { status: 'ok', service: 'local-copilot-gateway' });
      }

      if (!(await authorized(req))) return sendError(res, 401, 'invalid api key');
      if (rateLimited()) return sendError(res, 429, 'rate limit exceeded');

      if (req.method === 'GET' && path === '/v1/models') {
        const available = await models();
        return sendJson(res, 200, {
          object: 'list',
          data: available.map((m) => ({
            id: m.id,
            object: 'model',
            created: 0,
            owned_by: m.vendor || 'vscode',
            name: m.name,
            family: m.family,
            version: m.version,
            max_input_tokens: m.maxInputTokens,
          })),
        });
      }

      if (req.method === 'GET' && path.startsWith('/v1/models/')) {
        const wanted = decodeURIComponent(path.slice('/v1/models/'.length));
        const available = await models();
        const model = pickModel(available, wanted, cfg.modelAliases, '');
        if (!model) return sendError(res, 404, `model not found: ${wanted}`, 'model_not_found');
        return sendJson(res, 200, {
          id: model.id,
          object: 'model',
          created: 0,
          owned_by: model.vendor || 'vscode',
          name: model.name,
          family: model.family,
          version: model.version,
          max_input_tokens: model.maxInputTokens,
        });
      }

      if (req.method === 'POST' && path === '/v1/chat/completions') {
        return await handleChat(req, res);
      }

      return sendError(res, 404, `No route for ${req.method} ${path}`);
    } catch (err) {
      log(`request error ${err && err.message}`);
      if (!res.headersSent) sendError(res, 500, String((err && err.message) || err));
      else if (!res.writableEnded) res.end();
    }
  });

  return {
    server,
    config: cfg,
    refreshModels: () => models(true),
    listen() {
      return new Promise((resolve, reject) => {
        server.once('error', reject);
        server.listen(cfg.port, cfg.host, () => {
          server.removeListener('error', reject);
          resolve({ host: cfg.host, port: cfg.port });
        });
      });
    },
    close() {
      return new Promise((resolve) => {
        if (!server.listening) return resolve();
        server.close(() => resolve());
        if (typeof server.closeAllConnections === 'function') server.closeAllConnections();
      });
    },
  };
}

module.exports = { createGateway, isLoopbackHost, DEFAULTS };
