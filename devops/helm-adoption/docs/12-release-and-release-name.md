# 12 —— Release 与 Release.Name 是干什么的

> **一句话结论**：**Release.Name 是 Helm 的一次发布的"主键/句柄"**——
> 所有后续操作（upgrade / rollback / history / uninstall）都以 **名字 + 命名空间** 为定位坐标，
> 它不是资源名，而是"这次安装"这个记录的身份标识。

## Release 对象是什么

一次 `helm install` 的产物，Helm 把它当作一个整体对象来管理，里面主要有：

| 字段 | 作用 |
|---|---|
| `Name` | release 名，唯一标识这次安装（**主键**） |
| `Namespace` | 所在命名空间，和 Name 一起构成完整标识 |
| `Version` | revision 号，每次 upgrade +1，回滚的历史锚点 |
| `Info` | chart 名与版本、values、状态（deployed/failed/…） |
| `Manifest` | 渲染后的资源清单 |
| `Chart` | chart 本体（模板 + 元数据） |

物理上它存成一个 Secret：`sh.helm.release.v1.<name>.v<rev>`（type `helm.sh/release.v1`）。

## Release.Name 用来干什么

1. **定位**：`helm upgrade <name> <chart>`、`helm rollback <name>`、`helm history <name>`、
   `helm uninstall <name>` —— 都靠 (name, namespace) 找到对应的 release 记录。
2. **归属标记**：每个被管对象上写 `meta.helm.sh/release-name: <name>`，
   Helm 靠它判断"这个对象是不是我的"，从而决定敢不敢覆盖/删除。
3. **唯一性**：同一 namespace 内 release 名不能重复（`cannot re-use a name`），
   所以命名习惯带上环境/应用后缀，如 `myapp-prod`。

## 三点容易搞混

| 误区 | 事实 |
|---|---|
| release 名 = 资源名 | 无关。资源名由 chart 的 fullname helper 决定（见 [09](09-object-name-prefix-troubleshooting.md)） |
| release 名是 Helm 自动生成的 | 不是，是安装时你指定的：`helm install <name> <chart>` |
| 一个 release 只能装一份 chart | 不是。`helm install a ./chart1` 和 `helm install b ./chart2` 是两个独立 release；同一 chart 装两次要换名字 |

## 快速验证

```bash
helm list -n <ns>                 # 看有哪些 release（名字 + 状态 + revision）
helm get metadata <name> -n <ns>  # 看这个 release 的完整对象（Name/Version/Info/Manifest）
kubectl get secret sh.helm.release.v1.<name>.v1 -n <ns>
kubectl get deploy <res> -n <ns> -o jsonpath='{.metadata.annotations.meta\.helm\.sh/release-name}'
```
