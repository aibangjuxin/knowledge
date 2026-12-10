---
name: gcp-project-switch
description: >
  Inspect and switch the active Google Cloud project, account, and configuration for
  gcloud and kubectl. Use when the user mentions switching GCP project, gcloud config,
  active project, account, or configuration (切换项目/账号/配置). Read-only inspection is
  safe; switching requires explicit user confirmation.
argument-hint: "[project-id | configuration-name]"
disable-model-invocation: true
---

# GCP 项目 / 账号 / 配置 切换

## 何时使用

- 用户说“切到项目 X”“看看当前是哪个 project”“换个账号”“gcloud config”。
- 需要在执行任何 gcloud 命令前确认上下文（**强烈建议先做这一步**）。

## 安全约束（不可绕过）

1. **只读优先**：先只读地展示上下文，得到用户确认后再切换。
2. **切换前必须复述**：把“将从 A 切到 B”写出来，等用户明确同意。
3. **不代替用户登录**：`gcloud auth login` / `application-default login` 属交互式操作，
   只把命令交给用户执行，不要自己跑，也不要反复重试。
4. **不回显凭据**：不要 cat 任何 credentials 文件，不要打印 token。
5. **不改 IAM / 密钥**：禁止执行 `gcloud iam ... keys create`、
   `service-accounts ...`、`projects add-iam-policy-binding` 等。
6. **单条命令临时指定优于改全局配置**：能用 `--project` 就不要 `set project`。

## 流程

### Step 1 · 读取当前上下文（只读）

```bash
gcloud config list
gcloud config get-value project 2>/dev/null
gcloud auth list --filter=status:ACTIVE --format='value(account)'
gcloud config configurations list
```

### Step 2 · 确认目标

- 若用户给了 project id：优先用**具名配置**，避免污染默认配置：

  ```bash
  gcloud config configurations create <NAME> --project <PROJECT_ID>
  gcloud config configurations activate <NAME>
  ```

- 若只是临时操作某项目：用 `gcloud --project <PROJECT_ID> ...` 单条指定，不改配置。
- 若用户给了“账号”：切换账号需要 `gcloud auth login`（交互式，交给用户）。

### Step 3 · 切换后验证

```bash
gcloud config get-value project
gcloud auth list --filter=status:ACTIVE --format='value(account)'
gcloud container clusters list --project <PROJECT_ID> 2>&1 | head -20
```

### Step 4 · 汇报格式

```
当前上下文：account=<...>  project=<...>  config=<...>
本次操作：<切换/未切换>  原因：<...>
验证：<一条命令 + 关键输出>
```

## 常见错误

| 现象 | 处理 |
| --- | --- |
| gcloud: command not found | PATH 未包含 gcloud：见 05 章，或用绝对路径 |
| auth list 为空 | 让用户自己执行 `gcloud auth login` |
| 切换后权限不足 | 换账号或申请角色；不要重试超过一次 |
| 项目 ID 不存在 | 先 `gcloud projects list`，让用户确认项目 ID |
