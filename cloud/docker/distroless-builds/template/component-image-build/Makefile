# 本地入口。CI 跑的是同一套 scripts/，保证本地与 CI 行为一致。
.PHONY: validate fetch overrides candidate scan evidence promote

validate:
	scripts/00-validate.sh

fetch: validate
	scripts/10-fetch-source.sh

overrides: fetch
	scripts/20-apply-overrides.sh

# 本地候选构建（不推送）。推送候选：PUSH=1 make candidate
candidate: overrides
	scripts/30-build-artifact.sh

# 用法：make scan IMAGE_REF=<repository>@sha256:<digest> SCANNER=trivy
scan:
	IMAGE_REF=$(IMAGE_REF) SCANNER=$(SCANNER) scripts/40-scan-and-gate.sh

evidence:
	IMAGE_REF=$(IMAGE_REF) scripts/50-collect-evidence.sh

# 晋级需人工确认：make promote IMAGE_REF=... PROMOTE_CONFIRM=1
promote:
	IMAGE_REF=$(IMAGE_REF) PROMOTE_CONFIRM=$(PROMOTE_CONFIRM) scripts/60-promote.sh
