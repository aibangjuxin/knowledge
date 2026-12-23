# policy/vex/ —— VEX 声明

VEX 回答「这个 CVE 到底影不影响我们」，与 `../exceptions.yaml`
（「影响，但暂时接受」）是两回事，不要混用。

## 什么时候写 VEX

| 结论 | 状态 | 必须附带 |
|---|---|---|
| 误报 / 不可达 / 代码未编译进来 | `not_affected` | 机器可读 justification + 证据链接 |
| 受影响，正在修 | `affected` | action statement（打算怎么修/缓解） |
| 此版本已修复 | `fixed` | 绑定具体镜像 digest |
| 还在查 | `under_investigation` | 截止日（超期按 affected 处理） |

`not_affected` 的 justification 按可信度排序：
`component_not_present` > `vulnerable_code_not_present` >
`vulnerable_code_not_in_execute_path` >
`vulnerable_code_cannot_be_controlled_by_adversary` >
`inline_mitigations_already_exist`。
后两种是关于攻击者能力的判断，用之前要安全评审点头。

## 文件约定

- 一条声明一个文件：`<CVE-ID>.openvex.json`，格式见
  `example.openvex.json.example`。
- 证据（SBOM 节选、govulncheck 输出）链接到证据存储，不要只写结论。
- 上游或产物变化后声明可能失效：每次晋级前复核仍有效的声明。
