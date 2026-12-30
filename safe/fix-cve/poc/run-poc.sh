#!/usr/bin/env bash
# CVE-2026-102554 (Guava 反序列化 DoS) PoC 运行脚本
#
# 用法:
#   ./run-poc.sh 33.7.1-jre    # 受影响版本 -> 期望 OutOfMemoryError
#   ./run-poc.sh 33.8.0-jre    # 修复版本   -> 期望 IOException，无 OOM
set -euo pipefail

VER="${1:-33.8.0-jre}"
WORK_DIR="${GUAVA_POC_DIR:-/tmp/guavapoc}"
MAVEN_REPO="${MAVEN_REPO:-https://repo1.maven.org/maven2}"
JAR="${WORK_DIR}/guava-${VER}.jar"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

mkdir -p "${WORK_DIR}"

if [[ ! -f "${JAR}" ]]; then
  echo "[info] downloading guava-${VER}.jar ..."
  curl -fsSL -o "${JAR}" \
    "${MAVEN_REPO}/com/google/guava/guava/${VER}/guava-${VER}.jar"
fi

cp "${HERE}/CompactHashSetDeserPoc.java" "${WORK_DIR}/"
cd "${WORK_DIR}"
javac -cp "${JAR}" CompactHashSetDeserPoc.java
exec java -Xmx128m -cp "${JAR}:." CompactHashSetDeserPoc
