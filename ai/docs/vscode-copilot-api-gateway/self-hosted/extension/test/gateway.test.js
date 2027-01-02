'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { convertMessages, convertTools, pickModel } = require('../src/protocol');
const { createGateway } = require('../src/gateway');

test('system + tool round-trip conversion', () => {
  const messages = convertMessages([
    { role: 'system', content: 'You are opencode.' },
    { role: 'user', content: 'read the file' },
    {
      role: 'assistant',
      content: null,
      tool_calls: [
        { id: 'call_1', type: 'function', function: { name: 'read', arguments: '{"path":"a.txt"}' } },
      ],
    },
    { role: 'tool', tool_call_id: 'call_1', content: 'file contents' },
  ]);
  assert.equal(messages[0].role, 'user');
  assert.match(messages[0].parts[0].value, /\[System instructions\]/);
  assert.deepEqual(messages[2].parts[0], {
    type: 'tool_call',
    callId: 'call_1',
    name: 'read',
    input: { path: 'a.txt' },
  });
  assert.deepEqual(messages[3].parts[0], {
    type: 'tool_result',
    callId: 'call_1',
    content: 'file contents',
  });
});

test('tool_choice specific function narrows tools and requires a call', () => {
  const { tools, toolMode } = convertTools({
    tools: [
      { type: 'function', function: { name: 'read', parameters: { type: 'object' } } },
      { type: 'function', function: { name: 'edit', parameters: { type: 'object' } } },
    ],
    tool_choice: { type: 'function', function: { name: 'edit' } },
  });
  assert.equal(toolMode, 'required');
  assert.deepEqual(tools.map((t) => t.name), ['edit']);
});

test('pickModel honours aliases and refuses unknown models', () => {
  const models = [{ id: 'gpt-4o-copilot', family: 'gpt-4o' }];
  assert.equal(pickModel(models, 'gpt-4o', { 'gpt-4o': 'gpt-4o-copilot' }, '').id, 'gpt-4o-copilot');
  assert.equal(pickModel(models, 'nope', {}, ''), null);
});

function fakeModel() {
  return {
    id: 'fake-1',
    name: 'Fake One',
    vendor: 'copilot',
    family: 'fake',
    version: '1',
    maxInputTokens: 128000,
    async *send({ tools }) {
      yield { type: 'text', value: 'hello ' };
      if (tools && tools.length) {
        yield { type: 'tool_call', callId: 'call_9', name: tools[0].name, input: { path: 'x' } };
      } else {
        yield { type: 'text', value: 'world' };
      }
    },
    async countPromptTokens() {
      return 11;
    },
    async countTextTokens() {
      return 7;
    },
  };
}

async function withGateway(fn) {
  const gateway = createGateway({
    selectModels: async () => [fakeModel()],
    getApiKey: async () => 'test-key',
    config: { port: 0, rateLimitPerMinute: 0 },
  });
  // Port 0 = ephemeral; host check uses cfg.port, so patch after listen.
  await new Promise((resolve) => gateway.server.listen(0, '127.0.0.1', resolve));
  const { port } = gateway.server.address();
  gateway.config.port = port;
  try {
    await fn(`http://127.0.0.1:${port}`);
  } finally {
    await gateway.close();
  }
}

test('models endpoint requires auth and lists models', async () => {
  await withGateway(async (base) => {
    const denied = await fetch(`${base}/v1/models`);
    assert.equal(denied.status, 401);

    const ok = await fetch(`${base}/v1/models`, {
      headers: { Authorization: 'Bearer test-key' },
    });
    assert.equal(ok.status, 200);
    const body = await ok.json();
    assert.equal(body.data[0].id, 'fake-1');
    assert.equal(body.data[0].max_input_tokens, 128000);
  });
});

test('streaming chat emits tool_calls delta and finish_reason', async () => {
  await withGateway(async (base) => {
    const res = await fetch(`${base}/v1/chat/completions`, {
      method: 'POST',
      headers: { Authorization: 'Bearer test-key', 'Content-Type': 'application/json' },
      body: JSON.stringify({
        model: 'fake-1',
        stream: true,
        stream_options: { include_usage: true },
        messages: [{ role: 'user', content: 'hi' }],
        tools: [{ type: 'function', function: { name: 'read', parameters: { type: 'object' } } }],
      }),
    });
    assert.equal(res.status, 200);
    const text = await res.text();
    assert.match(text, /"content":"hello "/);
    assert.match(text, /"tool_calls":\[\{"index":0,"id":"call_9"/);
    assert.match(text, /"finish_reason":"tool_calls"/);
    assert.match(text, /"prompt_tokens":11/);
    assert.match(text, /data: \[DONE\]/);
  });
});

test('non-streaming chat and unknown model', async () => {
  await withGateway(async (base) => {
    const res = await fetch(`${base}/v1/chat/completions`, {
      method: 'POST',
      headers: { Authorization: 'Bearer test-key', 'Content-Type': 'application/json' },
      body: JSON.stringify({ model: 'fake-1', messages: [{ role: 'user', content: 'hi' }] }),
    });
    const body = await res.json();
    assert.equal(body.choices[0].message.content, 'hello world');
    assert.equal(body.usage.total_tokens, 18);

    const missing = await fetch(`${base}/v1/chat/completions`, {
      method: 'POST',
      headers: { Authorization: 'Bearer test-key', 'Content-Type': 'application/json' },
      body: JSON.stringify({ model: 'nope', messages: [{ role: 'user', content: 'hi' }] }),
    });
    assert.equal(missing.status, 404);
  });
});

test('browser origin is rejected (DNS-rebinding / CSRF guard)', async () => {
  await withGateway(async (base) => {
    const res = await fetch(`${base}/v1/models`, {
      headers: { Authorization: 'Bearer test-key', Origin: 'https://evil.example' },
    });
    assert.equal(res.status, 403);
  });
});

const { convertAnthropicMessages, convertAnthropicTools } = require('../src/anthropic');

test('anthropic conversion: system, tool_use, tool_result', () => {
  const messages = convertAnthropicMessages({
    system: 'You are an agent.',
    messages: [
      { role: 'user', content: 'read it' },
      {
        role: 'assistant',
        content: [{ type: 'tool_use', id: 'toolu_1', name: 'read', input: { path: 'a' } }],
      },
      {
        role: 'user',
        content: [{ type: 'tool_result', tool_use_id: 'toolu_1', content: 'contents' }],
      },
    ],
  });
  assert.match(messages[0].parts[0].value, /System instructions/);
  assert.equal(messages[2].parts[0].type, 'tool_call');
  assert.deepEqual(messages[3].parts[0], {
    type: 'tool_result',
    callId: 'toolu_1',
    content: 'contents',
  });
  const { tools, toolMode } = convertAnthropicTools({
    tools: [{ name: 'read', input_schema: { type: 'object' } }],
    tool_choice: { type: 'any' },
  });
  assert.equal(toolMode, 'required');
  assert.equal(tools[0].name, 'read');
});

test('anthropic endpoint streaming + usage stats', async () => {
  await withGateway(async (base) => {
    const res = await fetch(`${base}/v1/messages`, {
      method: 'POST',
      headers: { Authorization: 'Bearer test-key', 'Content-Type': 'application/json' },
      body: JSON.stringify({
        model: 'fake-1',
        max_tokens: 1024,
        stream: true,
        messages: [{ role: 'user', content: 'hi' }],
        tools: [{ name: 'read', input_schema: { type: 'object' } }],
      }),
    });
    assert.equal(res.status, 200);
    const text = await res.text();
    assert.match(text, /event: message_start/);
    assert.match(text, /"type":"tool_use"/);
    assert.match(text, /"stop_reason":"tool_use"/);
    assert.match(text, /event: message_stop/);

    const usage = await fetch(`${base}/v1/usage`, {
      headers: { Authorization: 'Bearer test-key' },
    });
    const stats = await usage.json();
    assert.equal(stats.requests, 1);
    assert.equal(stats.toolCalls, 1);
    assert.equal(stats.byEndpoint['/v1/messages'], 1);
    assert.equal(stats.lastModel, 'fake-1');
  });
});
