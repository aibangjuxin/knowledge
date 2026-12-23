# ADR-0001：运行时基础镜像 variant 选择

- 状态：__STATUS__（提议 / 已接受 / 已取代）
- 日期：__DATE__
- 决策人：__OWNER__

## 背景

本组件的运行时需求（4 变量表，见 01 篇 §2）：

| 变量 | 取值 |
|---|---|
| V1 上游语言 | Go / 非 Go |
| V2 源码取得 | Go module proxy / git / tarball |
| V3 产物形态 | 单镜像 / 镜像+manifests / CLI |
| V4 运行时需要 | 纯静态 / CA 证书 / git / helm / shell |

## 决策

基础镜像选用 `__BASE_IMAGE_VARIANT__`，理由：

- __REASON_1__
- __REASON_2__

## 备选与否决理由

| 备选 | 否决理由 |
|---|---|
| 更小的 variant | __WHY_NOT_SMALLER__ |
| 完整发行版 | __WHY_NOT_FULL_DISTRO__ |

## 后果

- L0（OS 层）CVE 面：≈0 / 小 / 大（与 variant 对应）。
- 排障方式：ephemeral debug container / debug 镜像临时替换（用后换回）。
- 复查触发：上游运行时需求变化，或每月 variant 复查（02 篇 §10.1）。
