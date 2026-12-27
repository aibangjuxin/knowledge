# 演示文稿（Presentations）

## 目录描述

本目录存放 **PowerPoint 演示文稿**（`.pptx`）。整理前它们位于 `other/ppt/presentations/`，
与讲解用的 Markdown 文稿分散在两处；整理后 **文稿已按领域归入各自技术目录**，
本目录只保留最终演示文件。

## 目录结构

```
presentations/
├── APPD.pptx                  # AppDynamics 演示（原始版）
├── appd-serene-pptx.pptx      # AppDynamics 演示（定制版）
├── reCAPTCHA.pptx             # reCAPTCHA 演示（原始版）
├── recaptcha-serene-pptx.pptx # reCAPTCHA 演示（定制版）
└── README.md                  # 本说明文件
```

## 对应的讲解文稿（已迁出本目录）

| 演示文稿 | 讲解文稿新位置 |
| :--- | :--- |
| AppDynamics | [sre/docs/appd.md](../sre/docs/appd.md)、[appd-bt.md](../sre/docs/appd-bt.md)、[appd-why-custom.md](../sre/docs/appd-why-custom.md) |
| reCAPTCHA | [safe/cross-site/recaptcha.md](../safe/cross-site/recaptcha.md) |
| SVG（曾在此） | [webservice/docs/svg.md](../webservice/docs/svg.md) |

## 快速检索

- AppDynamics：`APPD.pptx` / `appd-serene-pptx.pptx` + `sre/docs/appd*.md`
- reCAPTCHA：`reCAPTCHA.pptx` / `recaptcha-serene-pptx.pptx` + `safe/cross-site/recaptcha.md`
- 全库演示文稿索引：`python3 bin/gen-verify-search.py`（本目录不含 `.md`，故不进索引）
