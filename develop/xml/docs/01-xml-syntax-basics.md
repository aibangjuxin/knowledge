# XML 语法基础

> 目标：读懂并写出**良构（well-formed）**的 XML，能用 `xmllint` 自查错误。

## 1. 一个最小 XML 文档

```xml
<?xml version="1.0" encoding="UTF-8"?>
<deployPlan xmlns="https://example.com/schema/deploy-plan/1.0" version="1.0">
  <metadata>
    <name>example-apiname1</name>
    <owner>appteam</owner>
  </metadata>
  <targets id="target-1">
    <service>example-apiname1</service>
    <environment>staging</environment>
  </targets>
</deployPlan>
```

组成：

| 部分 | 说明 |
| --- | --- |
| XML 声明 | 可选，但建议写；`encoding` 必须与文件真实编码一致 |
| 根元素 | **有且仅有一个**，整个文档的容器 |
| 子元素 | 可嵌套，构成树 |
| 属性 | 挂在元素上，键值对 |
| 文本节点 | 元素之间的字符数据 |
| 注释 / 处理指令 | `<!-- -->`、`<?target data?>` |

### XML 声明的三个属性

```xml
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
```

- `version`：固定 `1.0`（也有 1.1 草案，但生态基本是 1.0）。
- `encoding`：`UTF-8` / `GBK` / `UTF-16`……**声明和实际不符会直接解析失败**。
- `standalone`：`yes` 表示文档自包含（不依赖外部 DTD）。

最佳实践：**统一 UTF-8 无 BOM**。BOM 会让部分解析器把 BOM 当作文本节点内容。

## 2. 元素与属性

```xml
<targets id="target-1" env="prod"/>
```

规则：

- 元素名区分大小写：`<Service>` 与 `<service>` 是两个元素。
- 名字必须以字母或下划线开头，只能含字母、数字、`.`、`-`、`_`（不能以 `xml` 开头，该前缀保留）。
- **属性值必须用引号包起来**（单引号或双引号都行，同一标签内保持一致）。
- **同一个元素里属性名不能重复**。
- 属性值里不能出现 `<`，也不能直接出现 `&`（要写成 `&amp;`）。
- 属性没有子元素，值只能是文本（复杂结构一律用子元素）。
- 属性**顺序无意义**（XML 解析后属性是集合，不是有序列表）。

### 属性还是子元素？

| 场景 | 选择 |
| --- | --- |
| 标识、开关、枚举型元数据 | 属性 `id="target-1"` |
| 有子结构、可嵌套、需要被 XPath 定位 | 子元素 `<service>` |
| 一段长文本 / 可能含 `<` 的内容 | 子元素（可用 CDATA） |
| 可能出现多次的键值对 | 子元素列表 `<label key=... value=.../>` |

判断标准：**值是否需要被单独定位/校验**。需要 XPath 精确匹配就用子元素。

## 3. 文本、实体与字符引用

### 预定义实体（5 个，永远可用）

| 实体 | 字符 | 说明 |
| --- | --- | --- |
| `&amp;` | `&` | 必须转义 |
| `&lt;` | `<` | 必须转义 |
| `&gt;` | `>` | 建议转义（`]]>` 必须转义） |
| `&quot;` | `"` | 属性值里建议转义 |
| `&apos;` | `'` | 属性值里建议转义 |

### 字符引用

```xml
<name>A&#65;B</name>       <!-- 十进制 -->
<name>A&#x41;B</name>      <!-- 十六进制 -->
```

用于表示 XML 1.0 不允许直接出现的控制字符（如 `&#x1F;`）。

### CDATA

```xml
<command><![CDATA[deployctl apply --env prod && echo "done"]]></command>
```

- CDATA 里的 `<`、`&` 不需要转义，适合塞脚本、SQL、正则。
- **CDATA 不能嵌套**，也不能包含 `]]>`。
- CDATA 段在解析后就是普通文本节点，和转义写法等价，**不要混用**（要么全转义，要么全 CDATA）。

### 踩坑：注释里不能出现连续两个连字符

```xml
<!-- 错误：xmllint --noout 会在注释里看到双连字符 -->
<!-- 错误 -->
```

实测报错：

```
$ xmllint --noout bad.xml
bad.xml:3: parser error : Comment must not contain '--' (double-hyphen)
```

写注释时用 `xmllint noout`、``--``` 之类的替代写法。

## 4. 处理指令（PI）

```xml
<?xml-stylesheet type="text/xsl" href="style.xsl"?>
<?deployctl version="2"?>
```

PI 以 `<?` 开始、`?>` 结束，不参与数据模型，常用于挂样式表或给自家工具传递元信息。

## 5. 命名空间

### 默认命名空间（推荐）

```xml
<deployPlan xmlns="https://example.com/schema/deploy-plan/1.0" version="1.0">
  <targets id="t-1">...</targets>
</deployPlan>
```

- `xmlns="URI"` 把**元素**的默认命名空间设为该 URI。
- **属性不受默认命名空间约束**：`version`、`id` 都不属于任何命名空间。
- 省略 `xmlns` 的元素、任何不带前缀的属性，都属于「无命名空间」。

### 带前缀（多命名空间混用时）

```xml
<dp:deployPlan xmlns:dp="https://example.com/schema/deploy-plan/1.0">
  <dp:targets id="t-1"/>
</dp:deployPlan>
```

### 硬性规则

- `xml`、`xmlns` 前缀是保留的，不能重新绑定。
- 命名空间 URI **不是 URL 也不会被下载**，它只是标识符；用 `https://example.com/schema/...` 这种可解析但不指向资源的 URI 是惯例。
- 命名空间**不会**自动应用到属性：`<dp:targets dp:id="x">` 与 `<dp:targets id="x">` 是两个不同的属性。
- 同一前缀在一个作用域内只能绑定一个 URI；重新绑定前缀在 XML 1.0 里是错误。

### 命名空间让 XPath 变麻烦

```bash
# 默认命名空间下，//targets 匹配不到任何东西（它匹配的是无命名空间元素）
xmllint --xpath '//targets' examples/deploy/deploy-plan.xml

# 正确写法：用 local-name()，或者显式绑定前缀
xmllint --xpath '//*[local-name()="targets"]' examples/deploy/deploy-plan.xml
```

这是用 XSD/Schematron 校验 XML 时最常见的「莫名其妙匹配不到」原因。

## 6. 良构性（well-formed）规则清单

一份 XML 要算良构，必须同时满足：

1. 有且仅有一个根元素。
2. 所有开始标签都有对应结束标签，且嵌套正确（不能交叉）。
3. 标签名合法。
4. 属性值有引号，同一元素内属性不重名。
5. `<` 只出现在标签、注释、CDATA、PI 中；裸文本里的 `&` 必须是合法实体。
6. 实体/字符引用合法（`&#x41;` 合法，`&#xZZ;` 非法）。
7. 注释里不含 `--`。
8. 字符都是 XML 1.0 允许的（禁止 `\x00`、`\x01` 等控制字符）。

良构 ≠ 合法：良构只管语法，元素顺序、必填项、类型全都不检查——那是 XSD 的事。

## 7. DTD（了解即可，实践上建议避免）

```xml
<!DOCTYPE deployPlan [
  <!ELEMENT deployPlan (metadata, targets*)>
  <!ENTITY appname "example-apiname1">
]>
```

DTD 能定义元素结构、属性、实体，但：

- DTD 定义的语法不是 XML（正则还是 `PCRE`，容易踩坑）；
- **DTD 是 XXE / 实体扩展攻击（billion laughs）的入口**，现代实践一律禁用外部 DTD；
- 能力上被 XSD / RELAX NG 完全覆盖。

结论：**只在校验历史遗留文件时读 DTD，不要用 DTD 作为新格式的 schema 来源。**

## 8. XPath 速查

| 表达式 | 含义 |
| --- | --- |
| `/deployPlan/targets` | 根下的直接子元素 |
| `//targets` | 任意深度的 targets |
| `//targets[@id="target-1"]` | 带指定属性 |
| `//targets[environment="prod"]` | 子元素值匹配 |
| `//*[local-name()="targets"]` | 忽略命名空间按本地名匹配 |
| `count(//targets)` | 计数 |
| `//targets/@id` | 取属性集合 |
| `string(//metadata/name)` | 取第一个文本 |

XPath 1.0 是 W3C 标准（2000 年），所有传统 XML 工具都支持；XPath 2.0/3.1 功能更强（序列、函数、FLWOR），但只有部分新库支持。

## 9. 常见报错速查

| `xmllint` 报错 | 原因 | 修法 |
| --- | --- | --- |
| `Opening and ending tag mismatch` | 标签没闭合或写错 | 检查标签名拼写 |
| `Extra content at the end of the document` | 有多个根元素 | 只保留一个根 |
| `Document is empty` | 文件为空 | 检查生成逻辑 |
| `AttValue: \" or ' expected` | 属性值没加引号 | 补引号 |
| `EntityRef: expecting ';''` | `&` 没转义 | 写成 `&amp;` |
| `Comment must not contain '--'` | 注释里有双连字符 | 换写法 |
| `Namespace prefix 'x' is not defined` | 前缀没声明 | 补 `xmlns:x` |
| `error parsing attribute name` | 属性名非法或用了保留前缀 | 改名 |
| `xmlParseErr: ` 开头 | 编码声明与实际不符 | 统一 UTF-8 无 BOM |

排查顺序建议：先用 `xmllint --format file.xml >/dev/null` 看报错行号，再用 `xmllint --format` 的输出对照结构。

## 10. 命令速查

```bash
xmllint --noout file.xml                  # 只检查良构性（错误写 stderr）
xmllint --format file.xml                 # 美化输出（注意：会重排空白）
xmllint --xpath '//x' file.xml            # XPath 查询
xmllint --c14n file.xml                   # 规范化（C14N）
xmllint --dropdtd --nonet file.xml        # 去掉 DTD、禁网络，用于安全处理不可信 XML
xmlstarlet sel -t -v '//x' file.xml       # 更顺手的查询工具（需自行安装）
```

> macOS 自带 `xmllint` 为 libxml2 2.9.13，Homebrew 版为 2.13.x；两者都支持
> `--schema` / `--schematron` / `--relaxng` / `--dropdtd` / `--nonet` / `--c14n` / `--xpath`。

下一步：[XML 校验体系](02-xml-validation.md)。
