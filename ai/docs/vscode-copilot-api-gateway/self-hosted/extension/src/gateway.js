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
const {
  convertAnthropicMessages,
  convertAnthropicTools,
  anthropicMessageId,
} = require('./anthropic');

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
  const startedAt = Date.now();
  const stats = {
    requests: 0,
    errors: 0,
    toolCalls: 0,
    promptTokens: 0,
    completionTokens: 0,
    totalLatencyMs: 0,
    byModel: {},
    byEndpoint: {},
    lastRequestAt: null,
    lastModel: null,
  };

  function recordStats({ endpoint, modelId, toolCallCount, usage, latencyMs, error }) {
    stats.requests += 1;
    if (error) stats.errors += 1;
    stats.toolCalls += toolCallCount || 0;
    if (usage) {
      stats.promptTokens += usage.prompt_tokens || usage.input_tokens || 0;
      stats.completionTokens += usage.completion_tokens || usage.output_tokens || 0;
    }
    stats.totalLatencyMs += latencyMs || 0;
    stats.lastRequestAt = new Date().toISOString();
    if (modelId) {
      stats.lastModel = modelId;
      const entry = stats.byModel[modelId] || { requests: 0, errors: 0, toolCalls: 0 };
      entry.requests += 1;
      if (error) entry.errors += 1;
      entry.toolCalls += toolCallCount || 0;
      stats.byModel[modelId] = entry;
    }
    stats.byEndpoint[endpoint] = (stats.byEndpoint[endpoint] || 0) + 1;
  }

  function getStats() {
    return {
      ...stats,
      byModel: { ...stats.byModel },
      byEndpoint: { ...stats.byEndpoint },
      activeRequests: active,
      uptimeSeconds: Math.round((Date.now() - startedAt) / 1000),
      avgLatencyMs: stats.requests ? Math.round(stats.totalLatencyMs / stats.requests) : 0,
    };
  }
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

  function mapUpstreamError(err) {
    const message = String((err && err.message) || err);
    const code = String((err && err.code) || '');
    if (/quota|rate.?limit|too many/i.test(message) || code === 'QuotaExceeded') {
      return { status: 429, code: 'quota_exceeded', message };
    }
    if (/consent|permission|not authorized|unauthorized/i.test(message) || code === 'NoPermissions') {
      return { status: 403, code: 'consent_required', message };
    }
    if (/not found|no model|unavailable/i.test(message)) {
      return { status: 404, code: 'model_unavailable', message };
    }
    return { status: 502, code: 'upstream_error', message };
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
      recordStats({
        endpoint: '/v1/chat/completions',
        modelId: model.id,
        toolCallCount,
        latencyMs: Date.now() - started,
      });
      log(`chat model=${model.id} stream=${stream} tools=${tools.length} tool_calls=${toolCallCount} ms=${Date.now() - started}`);
    } catch (err) {
      const aborted = controller.signal.aborted;
      recordStats({
        endpoint: '/v1/chat/completions',
        modelId: model.id,
        toolCallCount,
        latencyMs: Date.now() - started,
        error: true,
      });
      log(`chat error model=${model.id} aborted=${aborted} message=${err && err.message}`);
      if (stream && res.headersSent) {
        if (!res.writableEnded) {
          res.write(`data: ${JSON.stringify({ error: { message: String(err.message || err), type: 'gateway_error' } })}\n\n`);
          res.write('data: [DONE]\n\n');
          res.end();
        }
      } else if (!res.headersSent) {
        const mapped = mapUpstreamError(err);
        sendError(res, aborted ? 499 : mapped.status, mapped.message, mapped.code);
      }
    } finally {
      clearTimeout(timer);
      active -= 1;
    }
  }

  async function handleAnthropic(req, res) {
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
      lmMessages = convertAnthropicMessages(body);
    } catch (err) {
      return sendError(res, err.status || 400, err.message);
    }
    const { tools, toolMode } = convertAnthropicTools(body);
    const available = await models();
    if (!available.length) {
      return sendError(res, 503, 'no language models available: is VS Code signed in to Copilot and consent granted?', 'no_models');
    }
    const model = pickModel(available, body.model, cfg.modelAliases, cfg.defaultModel);
    if (!model) {
      return sendError(res, 404, `model not found: ${body.model}. Available: ${available.map((m) => m.id).join(', ')}`, 'model_not_found');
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
    const id = anthropicMessageId();
    const stream = body.stream === true;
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
        const write = (event, data) => res.write(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`);
        write('message_start', {
          type: 'message_start',
          message: {
            id, type: 'message', role: 'assistant', model: model.id,
            content: [], stop_reason: null, stop_sequence: null,
            usage: { input_tokens: 0, output_tokens: 0 },
          },
        });
        let blockIndex = -1;
        let textBlockOpen = false;
        for await (const event of events) {
          if (event.type === 'text' && event.value) {
            if (!textBlockOpen) {
              blockIndex += 1;
              textBlockOpen = true;
              write('content_block_start', {
                type: 'content_block_start', index: blockIndex,
                content_block: { type: 'text', text: '' },
              });
            }
            text += event.value;
            write('content_block_delta', {
              type: 'content_block_delta', index: blockIndex,
              delta: { type: 'text_delta', text: event.value },
            });
          } else if (event.type === 'tool_call') {
            if (textBlockOpen) {
              write('content_block_stop', { type: 'content_block_stop', index: blockIndex });
              textBlockOpen = false;
            }
            blockIndex += 1;
            toolCallCount += 1;
            const args = JSON.stringify(event.input || {});
            text += args;
            write('content_block_start', {
              type: 'content_block_start', index: blockIndex,
              content_block: { type: 'tool_use', id: event.callId, name: event.name, input: {} },
            });
            write('content_block_delta', {
              type: 'content_block_delta', index: blockIndex,
              delta: { type: 'input_json_delta', partial_json: args },
            });
            write('content_block_stop', { type: 'content_block_stop', index: blockIndex });
          }
        }
        if (textBlockOpen) write('content_block_stop', { type: 'content_block_stop', index: blockIndex });
        const usage = await usageFor(model, lmMessages, text);
        write('message_delta', {
          type: 'message_delta',
          delta: { stop_reason: toolCallCount ? 'tool_use' : 'end_turn', stop_sequence: null },
          usage: { output_tokens: usage.completion_tokens },
        });
        write('message_stop', { type: 'message_stop' });
        res.end();
      } else {
        const content = [];
        for await (const event of events) {
          if (event.type === 'text' && event.value) {
            text += event.value;
            const last = content[content.length - 1];
            if (last && last.type === 'text') last.text += event.value;
            else content.push({ type: 'text', text: event.value });
          } else if (event.type === 'tool_call') {
            toolCallCount += 1;
            text += JSON.stringify(event.input || {});
            content.push({ type: 'tool_use', id: event.callId, name: event.name, input: event.input || {} });
          }
        }
        const usage = await usageFor(model, lmMessages, text);
        sendJson(res, 200, {
          id, type: 'message', role: 'assistant', model: model.id,
          content,
          stop_reason: toolCallCount ? 'tool_use' : 'end_turn',
          stop_sequence: null,
          usage: { input_tokens: usage.prompt_tokens, output_tokens: usage.completion_tokens },
        });
      }
      recordStats({ endpoint: '/v1/messages', modelId: model.id, toolCallCount, latencyMs: Date.now() - started });
      log(`anthropic model=${model.id} stream=${stream} tools=${tools.length} tool_calls=${toolCallCount} ms=${Date.now() - started}`);
    } catch (err) {
      const aborted = controller.signal.aborted;
      recordStats({ endpoint: '/v1/messages', modelId: model.id, toolCallCount, latencyMs: Date.now() - started, error: true });
      log(`anthropic error model=${model.id} aborted=${aborted} message=${err && err.message}`);
      if (stream && res.headersSent) {
        if (!res.writableEnded) {
          res.write(`event: error\ndata: ${JSON.stringify({ type: 'error', error: { type: 'api_error', message: String(err.message || err) } })}\n\n`);
          res.end();
        }
      } else if (!res.headersSent) {
        const mapped = mapUpstreamError(err);
        sendError(res, aborted ? 499 : mapped.status, mapped.message, mapped.code);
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

      if (req.method === 'POST' && path === '/v1/messages') {
        return await handleAnthropic(req, res);
      }

      if (req.method === 'GET' && path === '/v1/usage') {
        return sendJson(res, 200, getStats());
      }

      if (req.method === 'GET' && path === '/v1/status') {
        const available = await models().catch(() => []);
        return sendJson(res, 200, {
          status: 'ok',
          service: 'local-copilot-gateway',
          version: cfg.version || '0.2.0',
          host: cfg.host,
          port: cfg.port,
          vendor: cfg.vendor || 'all',
          models: available.map((m) => m.id),
          stats: getStats(),
        });
      }

      if (req.method === 'GET' && path === '/openapi.json') {
        return sendJson(res, 200, {
          openapi: '3.0.3',
          info: { title: 'Local Copilot Gateway', version: cfg.version || '0.2.0' },
          servers: [{ url: `http://${cfg.host}:${cfg.port}` }],
          paths: {
            '/health': { get: { summary: 'Health check' } },
            '/v1/models': { get: { summary: 'List models visible in VS Code' } },
            '/v1/chat/completions': { post: { summary: 'OpenAI-compatible chat completions (streaming + tool calls)' } },
            '/v1/messages': { post: { summary: 'Anthropic-compatible messages (streaming + tool use)' } },
            '/v1/usage': { get: { summary: 'In-memory request statistics (no prompt content)' } },
            '/v1/status': { get: { summary: 'Gateway status, models and statistics' } },
          },
        });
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
    getStats,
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
