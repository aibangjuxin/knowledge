# Mail

邮件相关协议与调试知识库。

## 内容

- `smtp-ports-and-proxy.md` — SMTP 端口语义速查（25 / 465 / 587 / 2525）、465 vs 587 加密时机差异、Squid 代理能力边界
- `telnet-mail.md` — Telnet 邮件调试

## 关联

- [`../network/mail-integration-terminology.md`](../network/mail-integration-terminology.md) — 邮件接入术语澄清：Server Name / Service Name / EHLO Name / Service Account 的层级与判定方法
- [`../network/mail-apply.md`](../network/mail-apply.md) — Exchange Application Integration 申请表单填写（字段取值 + 网络授权）
- [`../network/smtp-egress-nhf-squid-analysis.md`](../network/smtp-egress-nhf-squid-analysis.md) — GKE 公网出网发邮件的可行性分析（NHF 三层路由 + Squid）
- NHF 出网机制详解 — 位于 `gcp` repo 的 `linux/networking/nhf.md`
