# XML 校验体系

> 目标：给内部部署工具用的 XML 配上**可执行、可进 CI 的校验链**。

## 1. 为什么不能只靠「写得没问题」

XML 校验能解决三类问题，而且**成本极低**（一条命令）：

| 问题 | 谁能抓 | 例子 |
| --- | --- | --- |
| 语法错 | 良构检查 | 标签没闭合、`&` 没转义 |
| 结构错 | XSD / RELAX NG | 少写必填字段、枚举值拼错、副本数是负数 |
| 业务错 | Schematron | 生产环境没有审批步骤、副本数超上限 |

第 3 类最值钱：它把「口头约定」变成**机器可执行的门禁**。

## 2. 三层校验模型

```
输入 XML
   │
   ├─① 良构检查    xmllint --noout            语法层，不通过就停
   ├─② 结构校验    xmllint --schema X.xsd     结构层：顺序/必填/类型/枚举
   └─③ 规则校验    xmllint --schematron P.sch 语义层：跨字段业务约束
```

**顺序不能颠倒**：良构性没过时，②③ 报出的都是噪音。

## 3. xmllint：一条命令顶一个校验器

`xmllint` 属于 libxml2，是最通用的 XML 命令行工具。

```bash
# ① 良构性
xmllint --noout file.xml

# ② XSD 校验
xmllint --noout --schema schema.xsd file.xml

# ③ Schematron 校验
xmllint --noout --schematron policy.sch file.xml

# ④ RELAX NG 校验
xmllint --noout --relaxng schema.rng file.xml

# ⑤ 只做 DTD 校验（历史遗留格式，新格式不要用）
xmllint --noout --valid file.xml

# ⑥ 其他常用
xmllint --format file.xml                    # 美化
xmllint --xpath '//*[local-name()="targets"]' file.xml
xmllint --c14n file.xml                      # 规范化（签名/比对）
xmllint --dropdtd --nonet file.xml           # 去 DTD + 禁网络，安全处理不可信 XML
```

### 退出码

| 码 | 含义 |
| --- | --- |
| 0 | 通过 |
| 1 | 参数/用法错误，或 schema 文件本身有问题 |
| 2 | 内部错误 |
| 3 | **校验未通过**（文档不符合 schema） |

CI 里只要判「非 0 即失败」即可；脚本层建议显式区分。

### 实测输出

```
$ xmllint --noout --schema examples/deploy/deploy-plan.xsd examples/deploy/deploy-plan-invalid.xml
examples/deploy/deploy-plan-invalid.xml:15: element 'targets': Missing attribute 'id'
...
examples/deploy/deploy-plan-invalid.xml fails to validate
$ echo $?
3
```

（不同 libxml2 版本措辞略有差异，但都会同时给出**行号 + 错误原因**。）

## 4. XSD（XML Schema）速查

XSD 是 XSD 1.0（W3C 标准，2001），生态最全：IDE 提示、代码生成、校验工具全都支持。

### 骨架

```xml
<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
           xmlns:dp="https://example.com/schema/deploy-plan/1.0"
           targetNamespace="https://example.com/schema/deploy-plan/1.0"
           elementFormDefault="qualified"
           attributeFormDefault="unqualified"
           version="1.0">

  <xs:element name="deployPlan" type="dp:DeployPlanType"/>

  <xs:complexType name="DeployPlanType">
    <xs:sequence>
      <xs:element name="metadata" type="dp:MetadataType"/>
      <xs:element name="targets" type="dp:TargetType" minOccurs="1" maxOccurs="unbounded"/>
      <xs:element name="stages"  type="dp:StageType" minOccurs="0" maxOccurs="unbounded"/>
    </xs:sequence>
    <xs:attribute name="version" type="xs:string" use="required"/>
  </xs:complexType>
</xs:schema>
```

### 关键点

| 概念 | 写法 | 说明 |
| --- | --- | --- |
| 命名空间 | `targetNamespace` + `xmlns:dp` | 必须与实例文档的 `xmlns` 一致 |
| 元素限定 | `elementFormDefault="qualified"` | 子元素也带命名空间（推荐） |
| 元素类型 | `complexType` / `simpleType` | 复杂结构 / 单值 |
| 顺序 | `sequence` / `choice` / `all` | 严格顺序 / 二选一 / 任意顺序（XSD 1.0 的 `all` 有子元素限制） |
| 次数 | `minOccurs` / `maxOccurs` | 默认 1 / 1 |
| 属性 | `xs:attribute use="required|optional|prohibited"` | 属性**不能有子元素** |
| 枚举 | `xs:enumeration` | **强烈推荐**：把取值范围写进 schema |
| 内置类型 | `xs:string` `xs:int` `xs:nonNegativeInteger` `xs:dateTime` `xs:boolean` | 比 string 更能挡错 |
| 引用完整性 | `xs:key` / `xs:keyref` | 类似数据库主键/外键 |
| 复用 | `xs:include`（同命名空间）/ `xs:import`（跨命名空间） | 拆 schema 用 |

### 枚举：性价比最高的一条规则

```xml
<xs:simpleType name="EnvironmentType">
  <xs:restriction base="xs:string">
    <xs:enumeration value="dev"/>
    <xs:enumeration value="staging"/>
    <xs:enumeration value="prod"/>
  </xs:restriction>
</xs:simpleType>
```

一个枚举写法把 `production` / `PROD` / `test` 这类拼写错误全部挡在 CI 之前。

### XSD 1.1 的 `xs:assert`

XSD 1.1 支持在 schema 里写断言，但 **libxml2 只支持 XSD 1.0**，跨字段断言请用 Schematron。

### 校验 schema 自己

```bash
xmllint --noout --schema http://www.w3.org/2001/XMLSchema.xsd schema.xsd   # 需要网络
```

离线环境可跳过，但至少保证 schema 文件本身良构：`xmllint --noout schema.xsd`。

## 5. Schematron：把业务规则写进 schema

Schematron 用 XPath 表达「跨元素、跨字段」的规则，ISO 标准，libxml2 内置支持。

```xml
<schema xmlns="http://purl.oclc.org/dsdl/schematron">
  <pattern id="prod-guard">
    <rule context="/*">
      <assert test="not(//*[local-name()='environment' and text()='prod'])
                        or //*[local-name()='step' and @when='approved']">
        目标包含 prod 环境时, 至少需要一个 when="approved" 的审批步骤
      </assert>
    </rule>
  </pattern>
</schema>
```

- `assert`：条件不满足 → **报错**（CI 失败）。
- `report`：条件满足 → **警告**（不失败）。
- `rule context`：XPath，选定规则作用的节点集合。

### libxml2 内置 Schematron 的限制（实测 2.13.x）

| 限制 | 现象 | 变通 |
| --- | --- | --- |
| `context` 不能带谓词 | `Failed to compile context expression` | 条件写进 `assert/@test` |
| `pattern` 下只接受 `rule` | `Expecting a rule element instead of title` | 删掉 `title`/`diagnostics` |
| 不支持命名空间前缀 | `Undefined namespace prefix` | XPath 里用 `local-name()` |
| 消息文本里的 `<` 必须转义 | 解析失败 | 写成 `&lt;` |

完整 ISO Schematron（`jing`、`iso-schematron-xslt`）没有这些限制，但要多装一个工具。

## 6. RELAX NG：更简洁的结构描述

紧凑语法示例见 `examples/deploy/deploy-plan.rng`。要点：

- `grammar` 上要声明 `ns="目标命名空间"`，否则报 `Expecting no namespace for element`。
- `datatypeLibrary="http://www.w3.org/2001/XMLSchema-datatypes"` 后可用 `<data type="nonNegativeInteger"/>`。
- 选择器是 `oneOrMore` / `zeroOrMore` / `optional` / `choice` / `interleave`。
- RELAX NG 默认**不关心元素顺序**（更像 XSD 的 `all`）。

## 7. 选型对照

| 维度 | XSD 1.0 | RELAX NG | Schematron | DTD |
| --- | --- | --- | --- | --- |
| 结构约束 | ✅ 强 | ✅ 强 | ❌ | ⚠️ |
| 跨字段业务规则 | ❌ | ❌ | ✅ | ❌ |
| 工具生态 | 最好 | 好（jing） | 一般（libxml2 内置） | 老旧 |
| IDE 支持 | 好 | 一般 | 差 | 差 |
| 安全风险 | 低 | 低 | 低 | **高（DTD 实体）** |
| 建议 | **新项目默认选它** | 备选 | 与 XSD 搭配 | 只读不写 |

## 8. 各语言集成

### Java（JDK 内置，无需依赖）

```java
SchemaFactory factory = SchemaFactory.newInstance(XMLConstants.W3C_XML_SCHEMA_NS_URI);
factory.setProperty(XMLConstants.ACCESS_EXTERNAL_DTD, "");     // 安全
factory.setProperty(XMLConstants.ACCESS_EXTERNAL_SCHEMA, "file");

Schema schema = factory.newSchema(new StreamSource(xsdFile));
Validator validator = schema.newValidator();
validator.validate(new StreamSource(xmlFile));   // 失败抛 SAXException
```

完整可运行版本：[examples/java/XmlValidate.java](../examples/java/XmlValidate.java)

```bash
java examples/java/XmlValidate.java examples/deploy/deploy-plan.xml examples/deploy/deploy-plan.xsd
# OK: deploy-plan.xml 通过 XSD 校验
```

### Python（lxml）

```python
from lxml import etree

parser = etree.XMLParser(no_network=True, resolve_entities=False, load_dtd=False)
schema = etree.XMLSchema(etree.parse("schema.xsd"))
doc = etree.parse("plan.xml", parser)

if not schema.validate(doc):
    for entry in schema.error_log:
        print(entry.line, entry.message)
```

完整版本（含 XPath 查询）：[examples/python/validate_xml.py](../examples/python/validate_xml.py)

```bash
python examples/python/validate_xml.py examples/deploy/deploy-plan.xml examples/deploy/deploy-plan.xsd \
  '//*[local-name()="environment"]/text()'
```

> 安装提示：系统 Python 常被 PEP 668 保护，`pip install lxml` 会报 `externally-managed-environment`；
> 用虚拟环境：`python3 -m venv .venv && .venv/bin/pip install lxml`。

### Node.js

Node **没有内置 XML 支持**，也没有内置 XSD 校验器。常见选择：

| 方案 | 说明 |
| --- | --- |
| `xmllint` 子进程 | 最省事：`child_process.execFileSync('xmllint', ['--noout','--schema',xsd,xml])` |
| `libxmljs2` | libxml2 的 Node 绑定，**需要本地编译**（node-gyp），CI 里不省心 |
| `@xmldom/xmldom` | 纯 JS DOM 解析，**不支持 XSD 校验**，只做解析 |
| `fast-xml-parser` | 高性能解析，无校验 |

建议：**校验放在 CI / 部署工具入口做一次**，运行时只做解析；不要在 Node 运行时引入 XSD 依赖。

### Go

- `encoding/xml`：标准库，只有解析，**没有 XSD 校验**。
- 校验方案：调用 `xmllint` 子进程，或引入封装 xmllint 的 Go 库。

### Shell / CI

统一走脚本：[scripts/validate-xml.sh](../scripts/validate-xml.sh)

```bash
./scripts/validate-xml.sh plan.xml --xsd schema.xsd --sch policy.sch --rng schema.rng
```

## 9. 接入 CI

```yaml
# .github/workflows/xml-validate.yml
- name: Validate XML
  run: |
    apt-get update && apt-get install -y libxml2-utils
    find . -name '*.xml' -not -path './.git/*' -print0 |
      xargs -0 -I{} ./scripts/validate-xml.sh {} --xsd schema/deploy-plan.xsd
```

更稳妥的做法：**把「XML 目录 + schema」当成一个单元校验**，而不是逐个文件猜 schema：

```bash
# schema 与实例一一对应时
for xsd in schema/*.xsd; do
  base="$(basename "$xsd" .xsd)"
  ./scripts/validate-xml.sh "instances/${base}.xml" --xsd "$xsd"
done
```

### 提交前钩子（pre-commit）

```bash
#!/usr/bin/env bash
# .git/hooks/pre-commit
for f in $(git diff --cached --name-only --diff-filter=ACM | grep '\.xml$'); do
  xmllint --noout "$f" || exit 1
done
```

## 10. 校验器自身的坑

1. **Schematron 的 `context` 不支持谓词**（见上表）。
2. **RELAX NG 忘写 `ns=`** → 命名空间不匹配，报 `Expecting no namespace for element`。
3. **XSD 里 `xs:sequence` 顺序写错** → 报 `Element 'x' expected...`，很多人误以为是实例写错。
4. **XSD 1.0 的 UPA 约束**：同一个内容模型里不能同时用 `xs:any` 和具体元素，容易报 `Unique Particle Attribution`。
5. **注释里的双连字符**会让整个文件解析失败（见 [01 文档](01-xml-syntax-basics.md)）。
6. **实例里 `xmlns` 与 schema 的 `targetNamespace` 不一致** → 报 `cannot find the declaration of element`。

下一步：[最佳实践](03-xml-best-practices.md)。
