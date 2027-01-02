'use strict';

/**
 * Anthropic Messages API <-> normalized-LM conversion.
 * Pure functions, no vscode import, unit-testable.
 * Normalized shapes are the ones defined in protocol.js.
 */

function textBlocks(content) {
  if (typeof content === 'string') return content;
  if (!Array.isArray(content)) return '';
  return content
    .filter((b) => b && b.type === 'text' && typeof b.text === 'string')
    .map((b) => b.text)
    .join('\n');
}

function convertAnthropicMessages(body) {
  const out = [];
  const system = textBlocks(body.system);
  if (system) {
    out.push({ role: 'user', parts: [{ type: 'text', value: `[System instructions]\n${system}` }] });
  }
  const messages = Array.isArray(body.messages) ? body.messages : [];
  for (const message of messages) {
    if (!message || typeof message !== 'object') continue;
    const role = message.role === 'assistant' ? 'assistant' : 'user';
    const parts = [];
    const content = message.content;
    if (typeof content === 'string') {
      if (content) parts.push({ type: 'text', value: content });
    } else if (Array.isArray(content)) {
      for (const block of content) {
        if (!block || typeof block !== 'object') continue;
        if (block.type === 'text' && block.text) {
          parts.push({ type: 'text', value: String(block.text) });
        } else if (block.type === 'tool_use' && block.name) {
          parts.push({
            type: 'tool_call',
            callId: String(block.id || `toolu_${parts.length}`),
            name: String(block.name),
            input: block.input && typeof block.input === 'object' ? block.input : {},
          });
        } else if (block.type === 'tool_result') {
          parts.push({
            type: 'tool_result',
            callId: String(block.tool_use_id || 'tool-call'),
            content: textBlocks(block.content) || (typeof block.content === 'string' ? block.content : ''),
          });
        } else if (block.type === 'image' && block.source && block.source.type === 'base64' && block.source.data) {
          parts.push({
            type: 'image',
            mimeType: block.source.media_type || 'image/png',
            dataBase64: block.source.data,
          });
        }
      }
    }
    if (parts.length) out.push({ role, parts });
  }
  if (!out.length) {
    throw Object.assign(new Error('messages contained no usable content'), { status: 400 });
  }
  return out;
}

function convertAnthropicTools(body) {
  const rawTools = Array.isArray(body.tools) ? body.tools : [];
  const choice = body.tool_choice || { type: 'auto' };
  if (!rawTools.length || choice.type === 'none') return { tools: [], toolMode: undefined };

  let tools = rawTools
    .filter((t) => t && t.name)
    .map((t) => ({
      name: String(t.name),
      description: typeof t.description === 'string' ? t.description : '',
      inputSchema:
        t.input_schema && typeof t.input_schema === 'object'
          ? t.input_schema
          : { type: 'object', properties: {} },
    }));

  let toolMode = 'auto';
  if (choice.type === 'any') toolMode = 'required';
  if (choice.type === 'tool' && choice.name) {
    const filtered = tools.filter((t) => t.name === choice.name);
    if (filtered.length) {
      tools = filtered;
      toolMode = 'required';
    }
  }
  return { tools, toolMode: tools.length ? toolMode : undefined };
}

function anthropicMessageId() {
  return `msg_${Date.now().toString(36)}${Math.random().toString(36).slice(2, 10)}`;
}

module.exports = { convertAnthropicMessages, convertAnthropicTools, anthropicMessageId };
