#!/usr/bin/env bash
# kb-search.sh — 个人知识库的统一检索入口（关键词 → 语义 → 索引 三级降级）
#
# 为什么要它：
#   1) 全仓库宽泛 grep（`grep -ril secret`）= 2.0s / 1218 条噪声，人和 Agent 都用不上；
#   2) 高区分度关键词 + tgrep 索引 = 0.02s / 几十条命中；
#   3) 语义问题（"上次那个 XX 的办法"）关键词抓不到 → 回落本地 RAG（热服务 ~1s）；
#   4) 关键词命中太多（噪声）→ 回落生成好的索引 verify-search.md 做主题路由。
#
# 用法：
#   bin/kb-search.sh "rex-md 预览"            # 自动三级
#   bin/kb-search.sh -m semantic "怎么解决"   # 强制语义
#   bin/kb-search.sh -f SecretProviderClass     # 只出文件路径
#   bin/kb-search.sh -c 2 "Secret Sync"        # 每个文件带 2 行上下文
#
# 依赖（缺哪个降级到哪个）：
#   tgrep  → 关键词层首选（trigram 索引，毫秒级）；没有就用 rg
#   rg     → 关键词层兜底
#   curl   → 语义层（本地 RAG 服务 http://127.0.0.1:8080/query）
#
# 退出码：0 命中；1 无命中；2 用法错误

set -uo pipefail

MODE="auto"
LIMIT=15
CONTEXT=0
FILES_ONLY=0
JSON_OUT=0
QUIET=0
SEMANTIC=1
declare -a ROOTS=()
declare -a TERMS=()

usage() {
  sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -p|--path)      ROOTS+=("$2"); shift 2 ;;
    -n|--limit)     LIMIT="$2"; shift 2 ;;
    -m|--mode)      MODE="$2"; shift 2 ;;
    -c|--context)   CONTEXT="$2"; shift 2 ;;
    -f|--files-only) FILES_ONLY=1; shift ;;
    -j|--json)      JSON_OUT=1; shift ;;
    -q|--quiet)     QUIET=1; shift ;;
    --no-semantic)  SEMANTIC=0; shift ;;
    -h|--help)      usage; exit 0 ;;
    --)             shift; while [[ $# -gt 0 ]]; do TERMS+=("$1"); shift; done ;;
    -*)             echo "未知参数: $1" >&2; exit 2 ;;
    *)              TERMS+=("$1"); shift ;;
  esac
done

if [[ ${#TERMS[@]} -eq 0 ]]; then
  echo "用法: kb-search.sh [选项] <查询词...>" >&2
  exit 2
fi

[[ ${#ROOTS[@]} -eq 0 ]] && ROOTS=("$HOME/git")

QUERY="$(printf '%s ' "${TERMS[@]}")"
QUERY="${QUERY% }"

# 拆词：按空白切，保留长度 >= 2 的词；CJK 也按整体保留（不做分词）
TERMS_CLEAN=()
for t in "${TERMS[@]}"; do
  for w in $t; do
    [[ ${#w} -ge 2 ]] && TERMS_CLEAN+=("$w")
  done
done
[[ ${#TERMS_CLEAN[@]} -eq 0 ]] && TERMS_CLEAN=("$QUERY")

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# 词表落盘，供打分脚本按序号取词
: > "$TMP/terms.txt"
for t in "${TERMS_CLEAN[@]}"; do printf '%s\n' "$t" >> "$TMP/terms.txt"; done

have() { command -v "$1" >/dev/null 2>&1; }

# ── 关键词层：tgrep（索引）优先，rg 兜底 ────────────────────────────────
KEYWORD_ENGINE="none"
if have tgrep; then KEYWORD_ENGINE="tgrep"; elif have rg; then KEYWORD_ENGINE="rg"; fi

run_keyword() {
  local term="$1" out="$2"
  : > "$out"
  local root
  for root in "${ROOTS[@]}"; do
    case "$root" in
      "$HOME"/git|"$HOME"/git/*)
        # 在 tgrep 索引覆盖范围内 → 走索引（毫秒级）
        if [[ "$KEYWORD_ENGINE" == "tgrep" ]]; then
          tgrep -c -F -- "$term" "$root" 2>/dev/null >> "$out" || true
        else
          rg -c -F --no-messages -- "$term" "$root" 2>/dev/null >> "$out" || true
        fi
        ;;
      *)
        # 索引范围外 → 必须用 rg：tgrep 会在目标目录里生成 .tgrep/ 索引目录
        rg -c -F --no-messages -- "$term" "$root" 2>/dev/null >> "$out" || true
        ;;
    esac
  done
  # 统一成 path:count（rg 的输出已是这个格式）
  sed -i '' 's|^\./||' "$out" 2>/dev/null || true
}

# ── 语义层：本地 RAG 服务 ──────────────────────────────────────────────
semantic_search() {
  local q="$1" out="$2"
  : > "$out"
  have curl || return 1
  curl -s -m 20 -X POST "${RAG_URL:-http://127.0.0.1:8080}/query" \
    -H 'Content-Type: application/json' \
    -d "{\"q\":$(python3 -c 'import json,sys;print(json.dumps(sys.argv[1]))' "$q"),\"k\":12,\"no_llm\":true,\"no_rerank\":true}" \
    2>/dev/null | python3 -c '
import json,sys
try: d=json.load(sys.stdin)
except Exception: sys.exit(0)
for s in d.get("sources",[]):
    p=s.get("file_path") or ""
    if p: print(p + "\t" + str(s.get("similarity",0)))
' >> "$out" 2>/dev/null || true
  [[ -s "$out" ]]
}

# ── 索引层：verify-search.md（自动生成的主题路由表）──────────────────────
REPO_ROOT="${KB_REPO_ROOT:-$HOME/git/knowledge}"
INDEX_FILE="${KB_INDEX:-$REPO_ROOT/verify-search.md}"
index_search() {
  local out="$1"; shift
  : > "$out"
  [[ -f "$INDEX_FILE" ]] || return 1
  local term
  for term in "$@"; do
    # verify-search.md 的条目形如：| `path/to/file.sh` | 描述 |
    grep -i -F -- "$term" "$INDEX_FILE" 2>/dev/null \
      | sed -n 's/^| `\([^`]*\)` *| *\(.*\)|$/\1/p' \
      | sed "s|^|$REPO_ROOT/|" >> "$out"
  done
  sort -u "$out" -o "$out"
  [[ -s "$out" ]]
}

# ── 执行各层 ───────────────────────────────────────────────────────────
# 计时用 perl（毫秒精度、比反复起 python3 便宜得多）
now_ms() { perl -MTime::HiRes=time -e 'printf "%.3f", time'; }
START="$(now_ms)"
SEM_FILE="$TMP/semantic.txt"
USED="keyword"

if [[ "$MODE" == "semantic" ]]; then
  semantic_search "$QUERY" "$SEM_FILE" || true
  USED="semantic"
elif [[ "$MODE" == "index" ]]; then
  if index_search "$TMP/index.txt" "${TERMS_CLEAN[@]}"; then
    # 转成打分脚本认识的 path:count 格式
    awk -F/ '{print $0 ":1"}' "$TMP/index.txt" > "$TMP/0.txt"
  fi
  USED="index"
elif [[ "$MODE" == "keyword" ]]; then
  :
else  # auto
  i=0
  for term in "${TERMS_CLEAN[@]}"; do
    run_keyword "$term" "$TMP/$i.txt"
    i=$((i+1))
  done
  TOTAL=$(cat "$TMP"/[0-9]*.txt 2>/dev/null | wc -l | tr -d ' ')
  # 命中为 0 或噪声太多 → 回落语义
  if [[ "$SEMANTIC" -eq 1 && ( "$TOTAL" -eq 0 || "$TOTAL" -gt 300 ) ]]; then
    if semantic_search "$QUERY" "$SEM_FILE"; then
      USED="keyword+semantic"
    fi
  fi
fi

# ── 打分排序 ───────────────────────────────────────────────────────────
python3 - "$TMP" "$LIMIT" "$FILES_ONLY" "$JSON_OUT" "$QUERY" "$USED" "$CONTEXT" "${ROOTS[*]}" <<'PY' > "$TMP/out.txt"
import json, os, sys, subprocess

tmp, limit, files_only, json_out, query, used, context, roots = sys.argv[1:9]
limit = int(limit); files_only = int(files_only); json_out = int(json_out); context = int(context)

terms = []
i = 0
while os.path.exists(os.path.join(tmp, f"{i}.txt")):
    terms.append(i); i += 1

scores, hits, distinct = {}, {}, {}
for idx in terms:
    path_file = os.path.join(tmp, f"{idx}.txt")
    term = ""
    # 词表从文件名旁的 terms 文件读
    tf = os.path.join(tmp, "terms.txt")
    if os.path.exists(tf):
        allterms = open(tf, encoding="utf-8").read().split("\n")
        term = allterms[idx] if idx < len(allterms) else ""
    tlow = term.lower()
    for line in open(path_file, encoding="utf-8", errors="ignore"):
        line = line.rstrip("\n")
        if not line:
            continue
        p, sep, cnt = line.rpartition(":")
        if not p:
            p, cnt = line, "1"
        try:
            c = int(cnt)
        except ValueError:
            c = 1
        base = min(c, 20)
        name = os.path.basename(p)
        if tlow and tlow in name.lower():
            base += 15
        elif tlow and tlow in p.lower():
            base += 5
        scores[p] = scores.get(p, 0) + base
        hits[p] = hits.get(p, 0) + c
        distinct[p] = distinct.get(p, 0) + 1

for p, d in distinct.items():
    scores[p] += (d - 1) * 10

sem = []
sem_file = os.path.join(tmp, "semantic.txt")
if os.path.exists(sem_file):
    for line in open(sem_file, encoding="utf-8", errors="ignore"):
        line = line.rstrip("\n")
        if not line:
            continue
        p, _, s = line.partition("\t")
        try:
            sim = float(s)
        except ValueError:
            sim = 0.0
        sem.append((p, sim))
        if p not in scores:
            scores[p] = 0
            hits[p] = 0
            distinct[p] = 0

# 语义文件额外加分（相似度 × 40），保证混排时语义结果靠前
for p, sim in sem:
    scores[p] += sim * 40

ranked = sorted(scores.items(), key=lambda kv: (-kv[1], kv[0]))[:limit]

if json_out:
    out = []
    for p, s in ranked:
        item = {"path": p, "score": round(s, 2), "hits": hits.get(p, 0), "terms": distinct.get(p, 0)}
        out.append(item)
    print(json.dumps({"query": query, "mode": used, "results": out}, ensure_ascii=False, indent=2))
    sys.exit(0)

if files_only:
    for p, _ in ranked:
        print(p)
    sys.exit(0)

if not ranked:
    print("# kb-search: 无命中")
    print(f"# 查询: {query}   模式: {used}")
    sys.exit(0)

print(f"# kb-search: {query}")
print(f"# 模式: {used}   命中文件: {len(ranked)}")
print()
for i, (p, s) in enumerate(ranked, 1):
    tag = ""
    for sp, sim in sem:
        if sp == p:
            tag = f"  [sem {sim:.2f}]"
            break
    print(f"{i:>2}. {s:>7.1f}  hits={hits.get(p,0):<4} {p}{tag}")
    d = os.path.dirname(p)
    if d:
        for cand in ("README.md", "readme.md", "index.md"):
            cand_path = os.path.join(d, cand)
            for root in roots.split():
                full = os.path.join(root, cand_path)
                if os.path.isfile(full):
                    print(f"     ↳ 同目录有 {cand}，先读它做路由")
                    break
            break
PY

cat "$TMP/out.txt"

if [[ "$CONTEXT" -gt 0 && "$FILES_ONLY" -eq 0 ]]; then
  echo
  echo "─── 上下文 ───"
  i=0
  for term in "${TERMS_CLEAN[@]}"; do
    run_keyword "$term" "$TMP/ctx$i.txt"
    i=$((i+1))
  done
  python3 - "$TMP" "$LIMIT" "${TERMS_CLEAN[@]}" <<'PY'
import os, sys
tmp, limit = sys.argv[1], int(sys.argv[2])
terms = sys.argv[3:]
files = []
sc = {}
for i in range(len(terms)):
    f = os.path.join(tmp, f"ctx{i}.txt")
    if not os.path.exists(f):
        continue
    for line in open(f, encoding="utf-8", errors="ignore"):
        line = line.rstrip("\n")
        if not line:
            continue
        p, _, c = line.rpartition(":")
        try:
            c = int(c)
        except ValueError:
            c = 1
        sc[p] = sc.get(p, 0) + min(c, 20)
for p, _ in sorted(sc.items(), key=lambda kv: -kv[1])[:limit]:
    print(f"\n### {p}")
    try:
        with open(p, encoding="utf-8", errors="ignore") as fh:
            for n, line in enumerate(fh, 1):
                if any(t.lower() in line.lower() for t in terms):
                    print(f"  {n}: {line.rstrip()[:180]}")
    except Exception:
        pass
PY
fi

END="$(now_ms)"
if [[ "$QUIET" -eq 0 && "$JSON_OUT" -eq 0 ]]; then
  awk -v s="$START" -v e="$END" 'BEGIN{printf "\n# 用时 %.3fs\n", e-s}'
fi
