#!/usr/bin/env bash
# 07-shadow-verify.sh
# 影子迁移验证: 比对"旧 K8s Secret 的值"与"新 CSI 挂载文件的值"是否一致 (只比哈希, 不打印明文)。
#
# 用法:
#   ./07-shadow-verify.sh -n my-namespace -d my-app \
#        -s old-k8s-secret -k password -m /var/secrets/password.txt
#
#   -n namespace   命名空间
#   -d deploy      Deployment 名称 (用于挑选 Pod, 可选)
#   -s secret      旧 K8s Secret 名称
#   -k key         旧 Secret 中的 key
#   -m path        新 CSI 挂载文件在容器内的路径
#   -c container   容器名 (可选, 默认第一个容器)
#
# 退出码: 0 = 一致; 1 = 不一致或无法比对
set -uo pipefail

NS=""; DEPLOY=""; SECRET=""; KEY=""; MOUNT=""; CONTAINER=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    -n|--namespace) NS="$2"; shift 2 ;;
    -d|--deploy) DEPLOY="$2"; shift 2 ;;
    -s|--secret) SECRET="$2"; shift 2 ;;
    -k|--key) KEY="$2"; shift 2 ;;
    -m|--mount) MOUNT="$2"; shift 2 ;;
    -c|--container) CONTAINER="$2"; shift 2 ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done

if [[ -z "$NS" || -z "$SECRET" || -z "$KEY" || -z "$MOUNT" ]]; then
  echo "缺少参数 (需要 -n -s -k -m)" >&2; exit 1
fi

echo "== 1. 定位 Pod =="
if [[ -n "$DEPLOY" ]]; then
  POD=$(kubectl get pods -n "$NS" -l "app=$DEPLOY" -o json 2>/dev/null | jq -r '.items[] | select(.status.phase=="Running") | .metadata.name' | head -1)
fi
if [[ -z "${POD:-}" ]]; then
  POD=$(kubectl get pods -n "$NS" -o json 2>/dev/null | jq -r '.items[] | select(.status.phase=="Running") | .metadata.name' | head -1)
fi
if [[ -z "$POD" ]]; then echo "  [FAIL] namespace $NS 没有 Running 的 Pod"; exit 1; fi
echo "  Pod: $POD"

if [[ -z "$CONTAINER" ]]; then
  CONTAINER=$(kubectl get pod "$POD" -n "$NS" -o json 2>/dev/null | jq -r '.spec.containers[0].name')
fi
echo "  Container: $CONTAINER"

echo "== 2. 旧 K8s Secret 哈希 =="
K8S_SHA=$(kubectl get secret "$SECRET" -n "$NS" -o jsonpath="{.data['$KEY']}" 2>/dev/null | base64 -d 2>/dev/null | shasum -a 256 | awk '{print $1}')
if [[ -z "$K8S_SHA" ]]; then
  echo "  [FAIL] 读取旧 Secret $SECRET/$KEY 失败 (不存在或 key 名错)"
  exit 1
fi
echo "  sha256(K8s Secret) = $K8S_SHA"

echo "== 3. 新 CSI 文件哈希 =="
FILE_SHA=$(kubectl exec -n "$NS" "$POD" -c "$CONTAINER" -- sha256sum "$MOUNT" 2>/dev/null | awk '{print $1}')
if [[ -z "$FILE_SHA" ]]; then
  echo "  [FAIL] 容器内读取 $MOUNT 失败 (CSI 未挂载 / 路径错 / 容器未运行)"
  echo "  排查: kubectl describe pod $POD -n $NS | grep -A5 Events"
  exit 1
fi
echo "  sha256(CSI file)   = $FILE_SHA"

echo "== 4. 比对 =="
if [[ "$K8S_SHA" == "$FILE_SHA" ]]; then
  echo "  [PASS] 两处值一致 -> 可进入 Phase 1 (应用切换为读文件)"
  exit 0
else
  echo "  [FAIL] 两处值不一致!"
  echo "  排查顺序:"
  echo "    1) SPC 里 resourceName 的版本是否正确 (locations/global 是否匹配)"
  echo "    2) GSM 中该版本的值是否与旧 K8s Secret 相同"
  echo "    3) KSA 是否已获得 secretAccessor"
  exit 1
fi

