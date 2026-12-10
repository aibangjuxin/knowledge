---
name: gcp-agent-credentials
description: >
  Use credentials that live only on this machine (ADC, kubeconfig, or a local
  credential file such as ~/.gcp-agent.env) to run gcloud/kubectl on the user's
  behalf, without ever printing secret values into the conversation. Use when a
  command needs a token, project credential, or proxy token that is stored locally
  (本地凭据/取 token/需要密钥/认证失败). Read-only inspection of what exists is
  allowed; secret VALUES must never be printed, echoed, or written into files.
argument-hint: "[what credential or command needs it]"
---

# 使用本机凭据（值不回显）

## 背景

Agent 的 shell 工具运行在非交互 shell 中，**不会**读取 `.zshrc` / `.bashrc`。
因此需要凭据时，**由 Agent 在使用的那一刻显式加载本地凭据文件**，
而不是依赖“环境变量自动继承”。凭据始终留在本机磁盘上，不进入对话上下文。

## 三种取法（按优先级）

| 优先级 | 方式 | 值是否进入上下文 | 说明 |
| --- | --- | --- | --- |
| **1** | 工具自带的凭据（gcloud ADC / kubeconfig / gh login） | ❌ 不进入 | 最安全，优先用 |
| **2** | 凭据文件 + wrapper 注入子进程 | ❌ 不进入 | 本 skill 的标准做法 |
| 3 | 直接把值读出来贴进命令/输出 | ⚠️ **会进入** | 仅在用户明确要求时，且用最小片段 |

## 标准动作

### Step 1 · 先确认“有什么”，不确认“是什么”

```bash
bash ~/.agent/with-agent-env.sh --env-file ~/.gcp-agent.env --list-names
```

只输出变量名。**禁止**执行 `cat`、`echo $TOKEN`、`printenv`（全量）、`env`（全量）。

### Step 2 · 需要用凭据时，把文件注入到子进程

```bash
bash ~/.agent/with-agent-env.sh --env-file ~/.gcp-agent.env -- gcloud container clusters list
bash ~/.agent/with-agent-env.sh --env-file ~/.gcp-agent.env -- kubectl get ns
```

等价的最小写法（不依赖 wrapper 时的兜底）：

```bash
set -a; . ~/.gcp-agent.env; set +a; gcloud container clusters list
```

关键点：**值只在子进程内展开**，命令输出里若不含它，它就不会出现在对话里。

### Step 3 · 校验“用了没有”，而不是“值是多少”

```bash
bash ~/.agent/with-agent-env.sh --env-file ~/.gcp-agent.env -- bash -c 'test -n "$GCP_TOKEN" && echo present'
```

只输出 `present` / `absent`。

## 硬性禁止

1. 不打印凭据值：不执行 `cat ~/.gcp-agent.env`、`echo $TOKEN`、`printenv`、`env`。
2. 不把值写进任何文件、命令历史、提交内容或 skill 正文。
3. 不把值作为命令行参数（会出现在 `ps` 与审计日志里）——用环境变量传给子进程。
4. 不把值贴进聊天后再“手动替换”。
5. 不修改凭据文件本身（不新增、不删除、不改权限以外的属性）；需要新增时先问用户。

## 出错时的处理

- 若命令报错信息里疑似回显了凭据（例如 `Invalid token XXXX`）：
  1. 立刻停止重复执行；
  2. 改用不回显的等价命令重试（如加 `--format="value(...)"`、把输出重定向到临时文件再脱敏读取）；
  3. 明确告知用户“刚才的输出可能包含凭据片段，建议轮换该凭据”。
- 若凭据无效/过期：告诉用户需要更新哪个变量名（**只说名字**），请用户自己编辑文件。

## 汇报格式

```
凭据来源：~/.gcp-agent.env（变量名：GCP_TOKEN, GCP_PROJECT）
使用方式：注入子进程，值未回显
验证：<命令 + 非敏感结果，如 present/absent 或资源列表>
异常：<无 / 需要用户更新哪个变量名>
```

## 落地约定（由用户预先配置好，Agent 不负责建文件）

```bash
# ~/.gcp-agent.env  (chmod 600)
export GCP_TOKEN="..."
export GCP_PROJECT="..."
```

- `~/.gcp-agent.env` 不进版本库（加入 `.gitignore`）。
- 建议 `.zshrc` 里只做 `[ -f ~/.gcp-agent.env ] && . ~/.gcp-agent.env`，
  这样“人”和“Agent”共用同一份来源。
