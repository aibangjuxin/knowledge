#!/usr/bin/env python3
"""05-gen-namespace-spc.py

依据盘点结果生成 SecretProviderClass (provider: gke) 清单。

输入:
  --inventory  盘点明细 CSV (scripts/00-inventory-k8s-secrets.sh 产出)
               列: namespace,kind,workload,container,secret,key,usage
  --mapping    密钥映射 CSV
               列: k8s_secret,gsm_project,gsm_secret,location,version,path
               - location: global 或区域名
               - version : 具体版本号 (如 1) 或 latest
               - path    : 容器内文件名 (默认与 k8s_secret 的 key 同名)

输出:
  --out        生成的 YAML 目录
  --scope      namespace (默认, 每个命名空间一个共享 SPC) | app (每个工作负载一个 SPC)

示例:
  ./05-gen-namespace-spc.py --inventory inventory-xxx/secret-inventory.csv \
      --mapping gsm-mapping.csv --out spc/ --scope namespace
"""
import argparse
import csv
import os
import sys
from collections import defaultdict


def read_csv(path):
    with open(path, newline="", encoding="utf-8-sig") as f:
        return list(csv.DictReader(f))


def resource_name(project, location, secret, version):
    if location in ("", "global"):
        return "projects/{}/secrets/{}/versions/{}".format(project, secret, version)
    return "projects/{}/locations/{}/secrets/{}/versions/{}".format(project, location, secret, version)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--inventory", required=True)
    ap.add_argument("--mapping", required=True)
    ap.add_argument("--out", default="./spc")
    ap.add_argument("--scope", choices=["namespace", "app"], default="namespace")
    ap.add_argument("--name-format", default=None,
                    help="namespace: 默认 {namespace}-secrets ; app: 默认 {namespace}-{workload}-secrets")
    args = ap.parse_args()

    inv = read_csv(args.inventory)
    mapping_rows = read_csv(args.mapping)

    # k8s secret -> GSM 映射 (同名多条时取第一条; 不同 key 用不同 path 区分)
    mapping = {}
    unmapped = set()
    image_pull = set()
    for row in mapping_rows:
        k8s_name = (row.get("k8s_secret") or "").strip()
        if not k8s_name:
            continue
        mapping.setdefault(k8s_name, row)

    # 命名空间/工作负载 -> 使用到的 (k8s_secret, key)
    usage = defaultdict(set)
    image_pull = set()
    for row in inv:
        ns = (row.get("namespace") or "").strip()
        workload = (row.get("workload") or "").strip()
        secret = (row.get("secret") or "").strip()
        key = (row.get("key") or "").strip()
        usage_type = (row.get("usage") or "").strip()
        if not secret or secret == "*":
            continue
        if usage_type == "imagePullSecrets":
            # 镜像仓库凭据: 不纳入本次迁移范围, 单独列出待安全团队定口径
            image_pull.add(secret)
            continue
        if args.scope == "namespace":
            usage[ns].add((secret, key))
        else:
            usage[(ns, workload)].add((secret, key))

    os.makedirs(args.out, exist_ok=True)

    written = []
    skipped = []
    for scope_key, items in sorted(usage.items()):
        if args.scope == "namespace":
            ns = scope_key
            name_tpl = args.name_format or "{namespace}-secrets"
            name = name_tpl.format(namespace=ns)
        else:
            ns, workload = scope_key
            name_tpl = args.name_format or "{namespace}-{workload}-secrets"
            name = name_tpl.format(namespace=ns, workload=workload)

        entries = []
        seen_paths = set()
        for secret, key in sorted(items):
            m = mapping.get(secret)
            if not m:
                unmapped.add(secret)
                continue
            gsm_project = (m.get("gsm_project") or "").strip()
            gsm_secret = (m.get("gsm_secret") or "").strip()
            location = (m.get("location") or "global").strip()
            version = (m.get("version") or "latest").strip()
            path = (m.get("path") or key or gsm_secret).strip()
            if not gsm_project or not gsm_secret:
                unmapped.add(secret)
                continue
            if path in seen_paths:
                continue
            seen_paths.add(path)
            entries.append((resource_name(gsm_project, location, gsm_secret, version), path))

        if not entries:
            skipped.append((scope_key, "no mapping"))
            continue

        lines = [
            "apiVersion: secrets-store.csi.x-k8s.io/v1",
            "kind: SecretProviderClass",
            "metadata:",
            "  name: {}".format(name),
            "  namespace: {}".format(ns),
            "  labels:",
            "    app.kubernetes.io/managed-by: gsm-migration",
            "    migration.gsm.io/scope: {}".format(args.scope),
            "spec:",
            "  provider: gke",
            "  parameters:",
            "    secrets: |",
        ]
        for rn, path in entries:
            lines.append('    - resourceName: "{}"'.format(rn))
            lines.append('      path: "{}"'.format(path))

        out_file = os.path.join(args.out, "secretproviderclass-{}.yaml".format(name))
        with open(out_file, "w", encoding="utf-8") as f:
            f.write("\n".join(lines) + "\n")
        written.append((out_file, len(entries)))

    print("生成 {} 个 SecretProviderClass (scope={})".format(len(written), args.scope))
    for f, n in written:
        print("  {:<70} {} 个密钥".format(f, n))
    if skipped:
        print("\n跳过 {} 个作用域 (无可用映射):".format(len(skipped)))
        for k, why in skipped:
            print("  {} ({})".format(k, why))
    if image_pull:
        print("\n以下为 imagePullSecrets (镜像仓库凭据), 未纳入本次迁移范围, 需安全团队单独定口径:")
        for s in sorted(image_pull):
            print("   - {}".format(s))
    if unmapped:
        print("\n!! 以下 K8s Secret 没有 GSM 映射, 需补充 mapping:")
        for s in sorted(unmapped):
            print("   - {}".format(s))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

