# XML 实践与校验

面向「用 XML 描述配置 / 部署计划」这类场景的速查手册：语法规则 → 校验体系 → 工程实践 → 安全与解析。

所有示例都可运行，位于本目录的 `examples/`，校验脚本在 `scripts/`。

## 目录

| 文档 | 内容 |
| --- | --- |
| [docs/01-xml-syntax-basics.md](docs/01-xml-syntax-basics.md) | XML 语法基础：元素、属性、实体、CDATA、命名空间、良构性、XPath 速查、常见报错 |
| [docs/02-xml-validation.md](docs/02-xml-validation.md) | 校验体系：良构 → XSD → Schematron 三层校验，`xmllint` 命令全解，Java / Python / Node / Go 集成，CI 门禁 |
| [docs/03-xml-best-practices.md](docs/03-xml-best-practices.md) | 最佳实践：格式规范、命名、结构设计、schema 复用与版本演进、反模式清单 |
| [docs/04-xml-security-and-parsing.md](docs/04-xml-security-and-parsing.md) | 安全与解析：XXE / 实体扩展攻击与防护、各语言安全配置、注入防护 |

## 目录结构

```
develop/xml/
├── README.md                  # 本文件：索引
├── docs/                      # 文档
│   ├── 01-xml-syntax-basics.md
│   ├── 02-xml-validation.md
│   ├── 03-xml-best-practices.md
│   └── 04-xml-security-and-parsing.md
├── examples/
│   ├── deploy/                # 部署计划示例（XSD / Schematron / RELAX NG 三套 schema）
│   ├── java/XmlValidate.java  # JDK 内置 XSD 校验器
│   └── python/validate_xml.py # lxml 校验 + XPath 查询
└── scripts/validate-xml.sh    # 一站式校验脚本（良构 + XSD + Schematron + RELAX NG）
```

## 30 秒上手

```bash
cd develop/xml

# 1) 良构性检查（标签是否配对、属性是否合法）
xmllint --noout examples/deploy/deploy-plan.xml

# 2) XSD 结构校验（元素/属性/类型/枚举）
xmllint --noout --schema examples/deploy/deploy-plan.xsd examples/deploy/deploy-plan.xml

# 3) Schematron 业务规则校验（跨字段约束）
xmllint --noout --schematron examples/deploy/deploy-policy.sch examples/deploy/deploy-plan.xml

# 4) 一条命令全跑（失败 exit 1）
./scripts/validate-xml.sh examples/deploy/deploy-plan.xml \
  --xsd examples/deploy/deploy-plan.xsd \
  --sch examples/deploy/deploy-policy.sch \
  --rng examples/deploy/deploy-plan.rng
```

反例（故意写错）：`examples/deploy/deploy-plan-invalid.xml`（XSD 报错）、
`examples/deploy/deploy-plan-policy-violation.xml`（Schematron 报错）。

## 三层校验模型

```
① 良构性 (well-formed)   语法层：标签配对、属性合法、字符合法   → xmllint --noout
② 结构合法性 (XSD/RNG)   结构层：元素顺序、必填、类型、枚举       → xmllint --schema
③ 业务合法性 (Schematron) 语义层：跨字段、跨元素的企业规则        → xmllint --schematron
```

调试顺序永远是 ① → ② → ③：语法错误会让后续校验器报出无意义的连锁错误。
