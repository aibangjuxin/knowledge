#!/usr/bin/env bash
# =============================================================================
# Script Name : iam-keys-audit.sh
# Description :
#   盘点项目内 Service Account 的 user-managed key（只读）。
#   对应设计文档里的「D 机制 / 凭据面」：不能被撤销的凭据必须清零。
#   给每把 key 算年龄，标出超 --warn-days 的旧 key，并给出分布摘要。
#
# Usage:
#   iam-keys-audit.sh [--project PROJECT] [--out DIR] [--warn-days N]
#                     [--include-system] [--fail-on-keys] [--json]
#
# Options:
#   --project PROJECT   目标项目（默认 gcloud config 的 project）
#   --out DIR           输出目录（默认 ./iam-keys-<project>-<timestamp>）
#   --warn-days N       超过 N 天算旧 key（默认 90）
#   --include-system    同时列出 Google-managed key（默认只查 user-managed）
#   --fail-on-keys      存在 user-managed key 就 exit 1（CI 门禁 / 验收断言用）
#   --json              额外把 summary 打到 stdout
#
# 产出:
#   <out>/sa-keys.json   原始收集结果
#   <out>/keys.csv       sa, keyId, validAfterTime, ageDays, flag
#   <out>/summary.json
#
# 依赖: gcloud（已认证）+ python3
# =============================================================================
set -euo pipefail

GREEN='\033[0;32m'; BLUE='\033[0;34m'; YELLOW='\033[1;33m'; RED='\033[0;31m'
CYAN='\033[0;36m'; NC='\033[0m'

usage() { sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

PROJECT=""; OUT_DIR=""; WARN_DAYS=90; INCLUDE_SYSTEM=0; FAIL_ON_KEYS=0; JSON_OUT=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project)        PROJECT="$2"; shift 2 ;;
    --out)            OUT_DIR="$2"; shift 2 ;;
    --warn-days)      WARN_DAYS="$2"; shift 2 ;;
    --include-system) INCLUDE_SYSTEM=1; shift ;;
    --fail-on-keys)   FAIL_ON_KEYS=1; shift ;;
    --json)           JSON_OUT=1; shift ;;
    -h|--help)        usage 0 ;;
    *) echo -e "${RED}未知参数: $1${NC}" >&2; usage 2 ;;
  esac
done

command -v gcloud >/dev/null 2>&1 || { echo -e "${RED}找不到 gcloud${NC}" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo -e "${RED}找不到 python3${NC}" >&2; exit 1; }
if [[ -z "$PROJECT" ]]; then PROJECT="$(gcloud config get-value project 2>/dev/null || true)"; fi
[[ -n "$PROJECT" && "$PROJECT" != "(unset)" ]] || { echo -e "${RED}未指定 --project 且无默认 project${NC}" >&2; exit 2; }

if [[ -z "$OUT_DIR" ]]; then OUT_DIR="./iam-keys-${PROJECT}-$(date +%Y%m%d-%H%M%S)"; fi
mkdir -p "$OUT_DIR/keys"

MANAGED_BY="user"
[[ "$INCLUDE_SYSTEM" == "1" ]] && MANAGED_BY="any"

echo -e "${CYAN}==> 列出 Service Accounts: $PROJECT${NC}"
gcloud iam service-accounts list --project "$PROJECT" --format=json > "$OUT_DIR/service-accounts.json"

echo -e "${CYAN}==> 盘点 key (managed-by=$MANAGED_BY)${NC}"
idx=0
while IFS= read -r sa_email; do
  [[ -z "$sa_email" ]] && continue
  gcloud iam service-accounts keys list --iam-account="$sa_email" --managed-by="$MANAGED_BY" --format=json \
    > "$OUT_DIR/keys/$(printf '%05d' "$idx").json" 2>/dev/null \
    || echo '[]' > "$OUT_DIR/keys/$(printf '%05d' "$idx").json"
  printf '%s\n' "$sa_email" > "$OUT_DIR/keys/$(printf '%05d' "$idx").sa"
  idx=$((idx + 1))
done < <(python3 - "$OUT_DIR/service-accounts.json" <<'PY'
import json, sys
try:
    for s in json.load(open(sys.argv[1], encoding="utf-8")):
        e = s.get("email")
        if e:
            print(e)
except Exception:
    pass
PY
)

echo -e "${CYAN}==> 汇总分析${NC}"
python3 - "$OUT_DIR" "$WARN_DAYS" "$FAIL_ON_KEYS" "$JSON_OUT" "$PROJECT" <<'PY'
import csv, json, os, sys
from datetime import datetime, timezone

out_dir = sys.argv[1]
warn_days = int(sys.argv[2])
fail_on_keys = sys.argv[3] == "1"
json_out = sys.argv[4] == "1"
project = sys.argv[5]
now = datetime.now(timezone.utc)

sas = []
try:
    sas = json.load(open(os.path.join(out_dir, "service-accounts.json"), encoding="utf-8"))
except Exception:
    sas = []

kdir = os.path.join(out_dir, "keys")
entries = []
rows = []
for fn in sorted(os.listdir(kdir)) if os.path.isdir(kdir) else []:
    if not fn.endswith(".json"):
        continue
    base = fn[:-5]
    sap = os.path.join(kdir, base + ".sa")
    sa = open(sap, encoding="utf-8").read().strip() if os.path.exists(sap) else base
    try:
        keys = json.load(open(os.path.join(kdir, fn), encoding="utf-8"))
    except Exception:
        keys = []
    entries.append({"sa": sa, "keys": keys})
    for k in keys or []:
        va = k.get("validAfterTime") or ""
        age = None
        try:
            if va:
                dt = datetime.fromisoformat(va.replace("Z", "+00:00"))
                age = int((now - dt).total_seconds() // 86400)
        except Exception:
            age = None
        flag = "OLD" if (age is not None and age >= warn_days) else ""
        rows.append({"sa": sa, "keyId": k.get("keyId", ""), "keyType": k.get("keyType", ""),
                     "validAfterTime": va, "ageDays": age, "flag": flag})

json.dump(entries, open(os.path.join(out_dir, "sa-keys.json"), "w", encoding="utf-8"),
          ensure_ascii=False, indent=2)

with open(os.path.join(out_dir, "keys.csv"), "w", newline="", encoding="utf-8") as fh:
    w = csv.writer(fh)
    w.writerow(["sa", "keyId", "keyType", "validAfterTime", "ageDays", "flag"])
    for r in sorted(rows, key=lambda x: (-(x["ageDays"] or -1), x["sa"])):
        w.writerow([r["sa"], r["keyId"], r["keyType"], r["validAfterTime"], r["ageDays"], r["flag"]])

sas_with = sorted({r["sa"] for r in rows})
old = [r for r in rows if r["flag"] == "OLD"]
summary = {
    "project": project,
    "saTotal": len(sas),
    "saWithKeys": len(sas_with),
    "keyTotal": len(rows),
    "warnDays": warn_days,
    "oldKeyCount": len(old),
    "oldestAgeDays": max([r["ageDays"] for r in rows if r["ageDays"] is not None], default=0),
    "oldKeys": old,
    "keys": rows,
}
json.dump(summary, open(os.path.join(out_dir, "summary.json"), "w", encoding="utf-8"),
          ensure_ascii=False, indent=2)

print("=" * 64)
print("  SA Key Audit (mechanism / credential surface)")
print("=" * 64)
print("Project          : %s" % project)
print("SA 总数          : %d" % len(sas))
print("有 key 的 SA     : %d" % len(sas_with))
print("key 总数         : %d" % len(rows))
print("最老 key         : %d 天" % summary["oldestAgeDays"])
print("超 %d 天         : %d" % (warn_days, len(old)))
print("")
if rows:
    print("%-44s %-14s %-8s %s" % ("SA", "KEY-ID", "AGE(d)", "FLAG"))
    print("%-44s %-14s %-8s %s" % ("-" * 44, "-" * 14, "-" * 8, "-" * 6))
    for r in sorted(rows, key=lambda x: -(x["ageDays"] or -1))[:40]:
        print("%-44s %-14s %-8s %s" % (
            r["sa"][:44], (r["keyId"] or "")[:14], r["ageDays"], r["flag"]))
    if len(rows) > 40:
        print("... 共 %d 条，详见 keys.csv" % len(rows))
else:
    print("✅ 没有发现 user-managed key")
print("")
print("产物: %s/keys.csv" % out_dir)
print("      %s/summary.json" % out_dir)

if json_out:
    print("\n--- SUMMARY JSON ---")
    print(json.dumps(summary, ensure_ascii=False, indent=2))

if fail_on_keys and rows:
    print("\n❌ FAIL: 存在 user-managed key（--fail-on-keys）", file=sys.stderr)
    sys.exit(1)
PY
