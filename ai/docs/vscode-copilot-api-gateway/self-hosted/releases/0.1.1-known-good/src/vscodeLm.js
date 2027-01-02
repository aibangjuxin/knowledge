'use strict';

/**
 * Adapter between the normalized gateway model interface and the real
 * VS Code Language Model API. This is the ONLY file that knows the
 * vscode.lm shapes; it never sees or stores a Copilot token. Identity,
 * seat, enterprise policy and the model allowlist are inherited from
 * the account VS Code is signed in with.
 */

function toVscodeParts(vscode, parts) {
  const out = [];
  for (const part of parts) {
    if (part.type === 'text') {
      out.push(new vscode.LanguageModelTextPart(part.value));
    } else if (part.type === 'tool_call') {
      out.push(new vscode.LanguageModelToolCallPart(part.callId, part.name, part.input || {}));
    } else if (part.type === 'tool_result') {
      out.push(
        new vscode.LanguageModelToolResultPart(part.callId, [
          new vscode.LanguageModelTextPart(part.content || ''),
        ]),
      );
    } else if (part.type === 'image') {
      const data = Buffer.from(part.dataBase64, 'base64');
      try {
        if (vscode.LanguageModelDataPart && typeof vscode.LanguageModelDataPart.image === 'function') {
          out.push(vscode.LanguageModelDataPart.image(data, part.mimeType));
        } else if (vscode.LanguageModelDataPart) {
          out.push(new vscode.LanguageModelDataPart(data, part.mimeType));
        } else {
          out.push(new vscode.LanguageModelTextPart('[image omitted: this VS Code version has no image part API]'));
        }
      } catch {
        out.push(new vscode.LanguageModelTextPart('[image omitted: model rejected image part]'));
      }
    }
  }
  return out.length ? out : [new vscode.LanguageModelTextPart('')];
}

function toVscodeMessages(vscode, messages) {
  return messages.map((message) => {
    const role =
      message.role === 'assistant'
        ? vscode.LanguageModelChatMessageRole.Assistant
        : vscode.LanguageModelChatMessageRole.User;
    return new vscode.LanguageModelChatMessage(role, toVscodeParts(vscode, message.parts));
  });
}

function wrapModel(vscode, model) {
  return {
    id: model.id,
    name: model.name,
    vendor: model.vendor,
    family: model.family,
    version: model.version,
    maxInputTokens: model.maxInputTokens,

    async *send({ messages, tools, toolMode, signal }) {
      const cts = new vscode.CancellationTokenSource();
      const onAbort = () => cts.cancel();
      if (signal) {
        if (signal.aborted) cts.cancel();
        else signal.addEventListener('abort', onAbort, { once: true });
      }
      try {
        const options = {
          justification: 'Local Copilot Gateway: request from a local tool (e.g. opencode) on this machine',
        };
        if (tools && tools.length) {
          options.tools = tools;
          options.toolMode =
            toolMode === 'required'
              ? vscode.LanguageModelChatToolMode.Required
              : vscode.LanguageModelChatToolMode.Auto;
        }
        const response = await model.sendRequest(toVscodeMessages(vscode, messages), options, cts.token);
        for await (const part of response.stream) {
          if (part instanceof vscode.LanguageModelTextPart) {
            if (part.value) yield { type: 'text', value: part.value };
          } else if (part instanceof vscode.LanguageModelToolCallPart) {
            yield {
              type: 'tool_call',
              callId: String(part.callId),
              name: String(part.name),
              input: part.input || {},
            };
          } else if (
            part &&
            typeof part.value === 'string' &&
            part.constructor &&
            /thinking|reasoning/i.test(part.constructor.name)
          ) {
            if (part.value) yield { type: 'reasoning', value: part.value };
          }
          // Unknown part types are ignored on purpose: the LM API adds
          // new part kinds over time and old gateways should not crash.
        }
      } finally {
        if (signal) signal.removeEventListener('abort', onAbort);
        cts.dispose();
      }
    },

    async countPromptTokens(messages) {
      let total = 0;
      for (const message of toVscodeMessages(vscode, messages)) {
        total += await model.countTokens(message);
      }
      return total;
    },

    async countTextTokens(text) {
      return model.countTokens(text);
    },
  };
}

function createVscodeModelSource(vscode, { vendor = 'copilot' } = {}) {
  return async function selectModels() {
    const selector = vendor ? { vendor } : undefined;
    const models = await vscode.lm.selectChatModels(selector);
    return models.map((model) => wrapModel(vscode, model));
  };
}

module.exports = { createVscodeModelSource, toVscodeMessages };
