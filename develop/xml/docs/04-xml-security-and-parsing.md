# XML 安全与解析

> 目标：**用户可控的 XML 绝不能直接交给默认配置的解析器**。XXE 至今仍是 OWASP 榜单常客。

## 1. 威胁模型

部署工具的 XML 通常来自：CI 流水线参数、用户提交的配置文件、上游系统返回的 XML。
这些输入都是**不可信的**，攻击点有四类：

| 攻击 | 原理 | 后果 |
| --- | --- | --- |
| **XXE**（XML 外部实体注入） | `DOCTYPE` + 外部实体 → 读本地文件 / SSRF | 泄露 `/etc/passwd`、密钥、云元数据 |
| **实体扩展 DoS**（billion laughs） | 实体递归嵌套 → 指数级膨胀 | CPU/内存打满（可致 DoS） |
| **XML 注入** | 用字符串拼接生成 XML，攻击者插入标签改变语义 | 绕过校验、篡改配置 |
| **资源耗尽** | 超大文档、深层嵌套、巨量属性 | 解析器 OOM / CPU 占用 |

## 2. XXE 原理

```xml
<?xml version="1.0"?>
<!DOCTYPE foo [
  <!ENTITY xxe SYSTEM "file:///etc/passwd">
]>
<root>&xxe;</root>
```

解析器会把 `&xxe;` 替换成文件内容；如果再配合 HTTP 协议，就是 SSRF：

```xml
<!ENTITY xxe SYSTEM "http://169.254.169.254/latest/meta-data/iam/security-credentials/">
```

**根因**：XML 1.0 允许 DTD 引用外部资源，而很多解析器默认允许。

## 3. 防护总原则

1. **不需要 DTD 就禁用 DTD**（首选）。
2. **禁止解析外部实体与外部 DTD**。
3. **禁止网络访问**（防 SSRF）。
4. **限制输入大小、深度、属性数、实体展开数**。
5. **生成 XML 用库，不要字符串拼接**。
6. **先校验（良构 + schema），再进入业务逻辑**。

## 4. 各语言的安全配置

### Java（JDK 内置）

```java
// ① 解析器层面
DocumentBuilderFactory dbf = DocumentBuilderFactory.newInstance();
dbf.setFeature("http://apache.org/xml/features/disallow-doctype-decl", true);   // 最有效：直接禁 DOCTYPE
dbf.setFeature("http://xml.org/sax/features/external-general-entities", false);
dbf.setFeature("http://xml.org/sax/features/external-parameter-entities", false);
dbf.setFeature("http://apache.org/xml/features/nonvalidating/load-external-dtd", false);
dbf.setXIncludeAware(false);
dbf.setExpandEntityReferences(false);

// ② 校验器层面
SchemaFactory sf = SchemaFactory.newInstance(XMLConstants.W3C_XML_SCHEMA_NS_URI);
sf.setProperty(XMLConstants.ACCESS_EXTERNAL_DTD, "");
sf.setProperty(XMLConstants.ACCESS_EXTERNAL_SCHEMA, "file");

Validator v = schema.newValidator();
v.setProperty(XMLConstants.ACCESS_EXTERNAL_DTD, "");
v.setProperty(XMLConstants.ACCESS_EXTERNAL_SCHEMA, "");
```

> 本仓库的 [examples/java/XmlValidate.java](../examples/java/XmlValidate.java) 已包含校验器层面的防护。
> JDK 17+ 默认对外部 DTD 做了限制，但**显式设置仍是好习惯**（且能覆盖老 JDK）。

### Python（lxml）

```python
from lxml import etree

parser = etree.XMLParser(
    no_network=True,          # 禁网络（防 SSRF）
    resolve_entities=False,   # 不展开实体（防 XXE / billion laughs）
    load_dtd=False,           # 不加载外部 DTD
    huge_tree=False,          # 限制文档大小与深度
)
```

> 更快也更安全的替代：`pip install defusedxml`，`defusedxml.lxml.parse(...)` 直接给出安全默认值。
> 注意 `lxml.etree.fromstring` 的默认解析器**会**解析实体，必须显式传上面这个 parser。

标准库 `xml.etree.ElementTree`：

```python
import xml.etree.ElementTree as ET

# Python 3.8+ 默认不展开外部实体，但仍建议显式禁止 DTD
parser = ET.XMLParser()  # ET 不支持外部实体，XXE 面较小
```

### Node.js

| 库 | 说明 |
| --- | --- |
| `@xmldom/xmldom` | 纯 JS，需自行确保不启用实体/外部资源 |
| `libxmljs2` | libxml2 绑定，**默认较安全**，但要显式设置 `noent: false`、`nonet: true` |
| `xmllint` 子进程 | 加 `--dropdtd --nonet` 参数 |

命令行安全处理：

```bash
xmllint --dropdtd --nonet --noout untrusted.xml
```

### Go

`encoding/xml` **不支持外部实体**（没有 DTD 实体展开功能），天然免疫 XXE；
仍需注意 `Decoder` 的 `Strict` 模式与输入大小限制。

## 5. XML 注入（生成端）

错误写法：

```python
# 危险：用户输入直接拼进 XML
xml = f"<service>{user_input}</service>"
```

攻击者输入 `</service><command>rm -rf /</command><service>` 就能改变语义。

正确写法：用库的转义能力。

```python
from xml.sax.saxutils import escape, quoteattr

safe = escape(user_input)              # 文本节点
attr = quoteattr(user_input)           # 属性值
```

Java：`StringEscapeUtils.escapeXml`（或 JDK 自带的 XML 转义工具）；
Go：`xml.EscapeText`；
Node：`fast-xml-parser` 默认会转义，或用 `xmlbuilder`。

**原则：永远用库生成 XML，不用字符串拼接。**

## 6. 资源限制

| 限制 | 建议 |
| --- | --- |
| 文件大小 | 部署计划这类文件通常 1 MB 足够 |
| 嵌套深度 | 限制在 100 层以内 |
| 元素/属性数量 | 防「几百万个空元素」 |
| 实体展开 | 禁用实体即可 |
| 解析超时 | 给外部进程加 timeout |

命令行：

```bash
# 限制读取大小（libxml2 支持 --maxmem 之类的间接手段，实践中用文件大小预检更可靠）
[ "$(stat -c%s file.xml)" -lt 1048576 ] || exit 1
```

## 7. 校验与信任的顺序

```
不可信 XML
   │
   ├─① 良构检查（含安全解析配置）    ← 解析时就用安全 parser
   ├─② XSD 校验                     ← 结构合法
   ├─③ Schematron 校验              ← 业务合法
   └─④ 才进入业务逻辑（取字段、拼命令）
```

⚠️ **不要用 DTD 来校验不可信 XML**（`xmllint --valid` 会加载外部 DTD）。

## 8. 排查清单

给一个「解析不可信 XML」的代码做安全 review 时，逐条问：

- [ ] 解析器是否禁用了 DOCTYPE / 外部实体？
- [ ] 是否禁用了网络访问？
- [ ] 是否有输入大小 / 深度限制？
- [ ] 生成 XML 时是否用了转义函数？
- [ ] 是否在解析前做了 schema 校验？
- [ ] 是否把解析异常当作正常错误路径处理（而不是 500）？
- [ ] 依赖是否锁定版本（防解析器漏洞）？
- [ ] 日志里是否会打印原始 XML（可能含敏感数据）？

## 9. 相关条目

- CWE-611：XML 外部实体引用注入（XXE）
- CWE-776：实体递归限制不当（billion laughs）
- OWASP XML Injection Prevention Cheat Sheet
- 本仓库 `safe/` 目录下的通用安全笔记

下一步：回到 [目录](../README.md) 或 [校验体系](02-xml-validation.md)。
