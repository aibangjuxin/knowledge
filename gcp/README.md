# GCP (Google Cloud Platform)
## 目录结构
```gcp/├── artifact-registry/├── diagram/├── gloo/├── istio-egress/├── asm/├── bigquery/├── buckets/├── armor-python/├── dedicated-armor/├── cloud-armor/├── cloud-run-automation/├── cloud-run-debug/├── cloud-run-spec/├── cloud-run-violation/├── container-validation/├── onboarding/├── verify/├── cloud-run/├── gcp-cost/├── cost/├── cross-project-gateway/├── cross-project/├── report/├── dashboard/├── docs/├── scripts/├── firestore/├── gateway/├── rolling/├── gce/├── gcp-cloud-build/├── assistant/├── linux-scripts/├── gcp-infor/├── docs/├── gke/├── glb/├── housekeep/├── ingress/├── lb/├── docs/├── scripts/├── splunk/├── logs/├── migrate-dns/├── migrate-secret-manage/├── migration-info/├── pop-migrate/├── migrate-gcp/├── misc/├── mtls-test/├── trust-config/├── mtls/├── psc-sre/├── psc-subnet/├── network/├── psc-sql/├── psc-sql-flow-demo/├── psa-psc/├── psc-dr/├── css2/├── pub-sub-cmek/├── pub-sub/├── recaptcha/├── sa/├── java-examples/├── list-secret/├── secret-manage/├── sql/├── storage/├── tools/├── README.md├── gsutil.md```
## 子目录内容
- `artifact-registry/`: 子目录: scripts (文件: cleanup-policy-assessment.md, README.md) — Artifact Registry Cleanup policy 评估报告与只读推演脚本
- `asm/`: 子目录: diagram, gloo, istio-egress
- `bigquery/`: 文件: big-query-bk.md, bigquery-base-practice.md, bigquery-how-to-insert-update.md, bigquey-cmek.md, create-table-from-other-pro.md ... (共 7 个文件)
- `buckets/`: 文件: QUICKREF.md, README.md, VERIFY-README.md, add-bucket-binding.sh, buckets-add-binging-sa.md ... (共 18 个文件)
- `example-infra-gcp-release/`: 文件: workflow.html, workflow.svg (example Infra GCP release workflow architecture — dark-themed SVG/HTML)
- `cloud-armor/`: 子目录: armor-python, dedicated-armor
- `cloud-run/`: 子目录: cloud-run-automation, cloud-run-debug, cloud-run-spec, cloud-run-violation, container-validation ... (共 7 个子目录)
- `cost/`: 子目录: gcp-cost
- `cross-project/`: 子目录: cross-project-gateway
- `dashboard/`: 子目录: report
- `firestore/`: 子目录: docs, scripts
- `gateway/`: (空目录)
- `gce/`: 子目录: rolling
- `gcp-cloud-build/`: 子目录: examples (文件: docker-to-cloudrun.yaml, nodejs-test-deploy.yaml, java-maven.yaml, golang-binary.yaml, terraform-plan-only.yaml, pubsub-trigger.yaml, cve-verify-pipeline.yaml, cve-fix-base-image.yaml, cve-fix-os-packages.yaml, cve-fix-go-deps.yaml); 文件: README.md, cloudbuild-guide.md, how-to-github-trigger-cloud-build.md, how-to-autofix-cve-with-cloud-build.md, gcp-cloud-build-concepts.md
- `gcp-infor/`: 子目录: assistant, linux-scripts
- `gke/`: 子目录: docs
- `glb/`: 文件: emergency-cutoff.sh, glb+psc.md, glb-emergency-cutoff.md, glb-retry-timeout.md, glb.md, target-https-proxies.md
- `housekeep/`: 文件: instance-delete.md
- `iam/`: 文件: project-iam-tighten-design.md, project-iam-tighten-design-deepseek.md, README.md; 子目录: scripts — Project 级 IAM 权限收敛（Tighten IAM Control）设计文档（两版）+ 只读盘点脚本（iam-audit / iam-bindings / iam-identity-graph / iam-keys-audit / iam-who-can）
- `ingress/`: 文件: backend-servie.md, control.md, gateway-httproute.md, gateway-lex.md, gke-ingress-stephen.md ... (共 21 个文件)
- `lb/`: 文件: backend-service.md, backend-timeout.md, compare-forward-peering.md, forwardingrule-monitor.md, global-https.md ... (共 18 个文件)
- `logs/`: 子目录: docs, scripts, splunk
- `migrate-gcp/`: 子目录: migrate-dns, migrate-secret-manage, migration-info, pop-migrate
- `misc/`: 文件: Capacity-Planning-and-Backup-Strategy.md, High-availability.md, Resilience.md, appd-ppt.md, big-memory-cpu.md ... (共 11 个文件)
- `mtls/`: 子目录: mtls-test, trust-config
- `network/`: 子目录: psc-sre, psc-subnet, firewall（Firewall 与 network tag 语义：多条规则共用同一 tag 时的匹配与并集语义、验证命令、可复现实验）；文件: nat-egress-allowlist.md（Cloud NAT 出口白名单：Cloud NAT Rules 的 CEL destination.ip 匹配、出口 firewall 白名单（ALLOW+基线 DENY 优先级）、Cloud NGFW/代理/防火墙设备方案对比、验证与审计）
- `psa-psc/`: 子目录: psc-sql, psc-sql-flow-demo, psc-dr (PSC 跨 Region DR：GKE + 跨项目 Cloud SQL 双 Endpoint 切流评估、演练 Runbook、部署/校验脚本)
- `pub-sub/`: 子目录: css2, pub-sub-cmek
- `recaptcha/`: 文件: recaptcha.md
- `sa/`: 文件: SA-Control-and-Compliance.md, active-serviceaccount.md, gcp-sa-housekeep.md, gcp-sa-json-quota.md, gke-ksa-iam-authentication-flow.md ... (共 20 个文件)
- `secret-manage/`: 子目录: java-examples, list-secret
- `sql/`: 文件: eid.md, gcp-postgresql.md, process_data.sh, sync_data.md
- `storage/`: 文件: cloud-bak.md, cloud-storage-transfer-service.md
- `tools/`: 文件: filter-jq.md, git.md, git.sh
- `vertex-ai/`: 文件: README.md, byoc-training.md, byoc-prediction.md, byoc-iam-cicd.md (Vertex AI BYOC 端到端：训练/推理/IAM/CI-CD/Pipelines)
