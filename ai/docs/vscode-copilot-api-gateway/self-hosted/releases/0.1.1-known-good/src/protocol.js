'use strict';

/**
 * Pure OpenAI <-> normalized-LM conversion.
 * No `vscode` import here, so this file is unit-testable with plain Node.
 *
 * Normalized message: { role: 'user'|'assistant', parts: Part[] }
 * Part: {type:'text',value}
 *     | {type:'image',mimeType,dataBase64}
 *     | {type:'tool_call',callId,name,input}
 *     | {type:'tool_result',callId,content}
 */

function parseJsonObject(text) {
  if (text && typeof text === 'object') return text;
  if (typeof text !== 'string' || text.trim() === '') return {};
  try {
    const parsed = JSON.parse(text);
    return parsed && typeof parsed === 'object' ? parsed : { value: parsed };
  } catch {
    return { _raw: text };
  }
}

function textFromContent(content) {
  if (typeof content === 'string') return content;
  if (!Array.isArray(content)) return content == null ? '' : String(content);
  return content
    .map((part) => {
      if (typeof part === 'string') return part;
      if (!part || typeof part !== 'object') return '';
      if (typeof part.text === 'string') return part.text;
      if (typeof part.content === 'string') return part.content;
      return '';
    })
    .filter(Boolean)
    .join('\n');
}

function partsFromContent(content) {
  if (typeof content === 'string') {
    return content ? [{ type: 'text', value: content }] : [];
  }
  if (!Array.isArray(content)) {
    const text = textFromContent(content);
    return text ? [{ type: 'text', value: text }] : [];
  }
  const parts = [];
  for (const part of content) {
    if (typeof part === 'string') {
      if (part) parts.push({ type: 'text', value: part });
      continue;
    }
    if (!part || typeof part !== 'object') continue;
    if (['text', 'input_text', 'output_text'].includes(part.type) && typeof part.text === 'string') {
      if (part.text) parts.push({ type: 'text', value: part.text });
      continue;
    }
    // OpenAI image_url (data URL only; we never fetch remote URLs) and
    // Responses-style input_image.
    const url =
      (part.type === 'image_url' && part.image_url && part.image_url.url) ||
      (part.type === 'input_image' && (part.image_url || part.url)) ||
      null;
    if (typeof url === 'string') {
      const match = /^data:([^;,]+);base64,(.+)$/s.exec(url);
      if (match) {
        parts.push({ type: 'image', mimeType: match[1], dataBase64: match[2] });
      } else {
        parts.push({ type: 'text', value: '[image omitted: only data: URLs are forwarded]' });
      }
      continue;
    }
    if (typeof part.text === 'string' && part.text) {
      parts.push({ type: 'text', value: part.text });
    }
  }
  return parts;
}

function convertMessages(messages) {
  if (!Array.isArray(messages) || messages.length === 0) {
    throw Object.assign(new Error('messages must be a non-empty array'), { status: 400 });
  }
  const out = [];
  for (const message of messages) {
    if (!message || typeof message !== 'object') continue;
    const role = message.role || 'user';

    if (role === 'system' || role === 'developer') {
      // VS Code Language Model API has no system role. Carry the
      // instructions as the first user message, explicitly labelled,
      // which is what the model can actually see.
      const text = textFromContent(message.content);
      if (text) {
        out.push({
          role: 'user',
          parts: [{ type: 'text', value: `[System instructions]\n${text}` }],
        });
      }
      continue;
    }

    if (role === 'tool' || role === 'function') {
      const callId = message.tool_call_id || message.name || 'tool-call';
      out.push({
        role: 'user',
        parts: [
          {
            type: 'tool_result',
            callId: String(callId),
            content: textFromContent(message.content),
          },
        ],
      });
      continue;
    }

    if (role === 'assistant') {
      const parts = partsFromContent(message.content);
      const toolCalls = Array.isArray(message.tool_calls) ? message.tool_calls : [];
      for (const call of toolCalls) {
        const fn = (call && call.function) || {};
        if (!fn.name) continue;
        parts.push({
          type: 'tool_call',
          callId: String(call.id || `call_${parts.length}`),
          name: String(fn.name),
          input: parseJsonObject(fn.arguments),
        });
      }
      // Legacy function_call shape.
      if (message.function_call && message.function_call.name) {
        parts.push({
          type: 'tool_call',
          callId: 'call_legacy',
          name: String(message.function_call.name),
          input: parseJsonObject(message.function_call.arguments),
        });
      }
      if (parts.length) out.push({ role: 'assistant', parts });
      continue;
    }

    // user (and anything unknown is treated as user input)
    const parts = partsFromContent(message.content);
    if (parts.length) out.push({ role: 'user', parts });
  }
  if (out.length === 0) {
    throw Object.assign(new Error('messages contained no usable content'), { status: 400 });
  }
  return out;
}

function convertTools(body) {
  const rawTools = Array.isArray(body.tools) ? body.tools : [];
  const choice = body.tool_choice;

  if (choice === 'none' || rawTools.length === 0) {
    return { tools: [], toolMode: undefined };
  }

  let tools = rawTools
    .map((tool) => {
      const fn = (tool && tool.function) || tool || {};
      if (!fn.name) return null;
      const schema =
        fn.parameters && typeof fn.parameters === 'object'
          ? fn.parameters
          : { type: 'object', properties: {} };
      return {
        name: String(fn.name),
        description: typeof fn.description === 'string' ? fn.description : '',
        inputSchema: schema,
      };
    })
    .filter(Boolean);

  let toolMode = 'auto';
  if (choice === 'required') {
    toolMode = 'required';
  } else if (choice && typeof choice === 'object') {
    // Specific-function choice: VS Code only has Auto/Required, so narrow
    // the tool list to the requested function and require a call.
    const wanted =
      (choice.function && choice.function.name) || choice.name || null;
    if (wanted) {
      const filtered = tools.filter((t) => t.name === wanted);
      if (filtered.length) {
        tools = filtered;
        toolMode = 'required';
      }
    }
  }
  return { tools, toolMode: tools.length ? toolMode : undefined };
}

function pickModel(models, requested, aliases, defaultModel) {
  if (!models.length) return null;
  const aliasMap = aliases && typeof aliases === 'object' ? aliases : {};
  const wanted = requested || defaultModel || null;
  if (!wanted) return models[0];
  const resolved = aliasMap[wanted] || wanted;
  return (
    models.find((m) => m.id === resolved) ||
    models.find((m) => m.id === wanted) ||
    models.find((m) => m.name === resolved) ||
    models.find((m) => m.family === resolved) ||
    null
  );
}

function completionId() {
  return `chatcmpl-${Date.now().toString(36)}${Math.random().toString(36).slice(2, 10)}`;
}

function chunk({ id, created, model, delta, finishReason = null, usage }) {
  const body = {
    id,
    object: 'chat.completion.chunk',
    created,
    model,
    choices: [{ index: 0, delta, finish_reason: finishReason }],
  };
  if (usage) body.usage = usage;
  return body;
}

function estimateTokens(text) {
  if (!text) return 0;
  return Math.max(1, Math.ceil(String(text).length / 4));
}

function messagesToPlainText(messages) {
  return messages
    .map((m) =>
      m.parts
        .map((p) => {
          if (p.type === 'text') return p.value;
          if (p.type === 'tool_result') return p.content;
          if (p.type === 'tool_call') return JSON.stringify(p.input || {});
          return '';
        })
        .join('\n'),
    )
    .join('\n');
}

module.exports = {
  convertMessages,
  convertTools,
  pickModel,
  completionId,
  chunk,
  estimateTokens,
  messagesToPlainText,
  parseJsonObject,
  textFromContent,
};
