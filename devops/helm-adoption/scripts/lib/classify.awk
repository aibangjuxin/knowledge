# classify.awk —— 比较两份 "key = value" 扁平化清单（yq -o=props 输出，已排序）
# 输入：每行前缀 "C<TAB>"（left）或 "L<TAB>"（right）
# 输出：
#   DIFF<TAB>key<TAB>left值<TAB>right值
#   SAME<TAB>key
#   ADD<TAB>key<TAB>left值
#   LIVEONLY<TAB>key<TAB>right值
function keyof(line,   i) { i = index(line, " = "); if (i == 0) return line; return substr(line, 1, i - 1) }
function valof(line,   i) { i = index(line, " = "); if (i == 0) return ""; return substr(line, i + 3) }
$1 == "C" { k = keyof($2); ck[k] = valof($2); corder[++n] = k; next }
$1 == "L" { k = keyof($2); lk[k] = valof($2); lorder[++m] = k; next }
END {
  for (i = 1; i <= n; i++) {
    k = corder[i]
    if (k in lk) {
      if (ck[k] != lk[k]) printf "DIFF\t%s\t%s\t%s\n", k, ck[k], lk[k]
      else printf "SAME\t%s\n", k
    } else {
      printf "ADD\t%s\t%s\n", k, ck[k]
    }
  }
  for (i = 1; i <= m; i++) {
    k = lorder[i]
    if (!(k in ck)) printf "LIVEONLY\t%s\t%s\n", k, lk[k]
  }
}
