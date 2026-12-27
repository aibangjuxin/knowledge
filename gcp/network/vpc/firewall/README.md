# GCP Network / Firewall 专题

> **本文是本目录的入口**：GCP VPC 防火墙规则（firewall rules）与 network tag 的行为语义、验证方法与设计规范。

| 文档 | 内容摘要 |
|:---|:---|
| [network-tag-and-firewall-rules.md](network-tag-and-firewall-rules.md) | **多条 firewall rule 共用同一个 network tag 时到底发生什么**：tag 不是"规则指针"而是纯字符串选择器；候选集 → 流量条件交集 → priority 裁决 → 隐式规则（ingress deny / egress allow）的完整评估链；"并集"导致的静默扩权风险；可复现实验 T1–T5；排查速查卡 |

## 30 秒结论

```
1. GCP 只要求 firewall rule 名字在 同 network + 同 direction 内唯一；
   network tag 没有任何唯一性/归属约束 → 多条规则引用同一个 tag 完全合法。
2. 给 VM 打 tag ≠ 绑定到某条规则，而是让该 VM 成为所有引用此 tag 的规则的候选目标。
3. 真正裁决的是 方向 + priority + 源/目的 CIDR + 端口 + 动作。
4. 有效权限是"所有命中规则允许集的并集"，再被更高优先级的 DENY 减去 → 新增同 tag 规则会静默扩权。
5. GCP 隐式规则：ingress deny all（65535），egress allow all（65535）。
```

## 关联文档

- [../psc-subnet/](../psc-subnet/) —— PSC / 子网方向的跨项目流量放通
- [../../cross-project/cross-project-firewall-netpol/](../../cross-project/cross-project-firewall-netpol/) —— 按实例视角的 PSC firewall 决策树
