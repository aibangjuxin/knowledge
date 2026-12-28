# XML 最佳实践

> 目标：让 XML 文件**可读、可 diff、可校验、可演进**——这四点决定一个 XML 格式能不能活过一年。

## 1. 格式规范（先统一，再谈内容）

| 项 | 约定 | 原因 |
| --- | --- | --- |
| 编码 | UTF-8，**无 BOM** | BOM 会变成一个隐藏文本节点 |
| 换行 | LF（\n） | 跨平台一致，diff 干净 |
| 缩进 | 2 空格，元素换行缩进 | 可读 |
| 声明 | 固定 `<?xml version="1.0" encoding="UTF-8"?>` | 所有文件第一行一样，便于工具识别 |
| 属性顺序 | 固定（id → 业务属性） | XML 属性顺序无意义，但**人眼 diff 需要稳定** |
| 空元素 | 一律写 `<foo/>`（不写 `<foo></foo>`） | 统一风格 |
| 空行 | 不用空行分隔同层元素 | 减少无意义 diff |
| 文件末尾 | 保留一个换行 | POSIX 友好 |
| 注释 | 顶部写「用途 + schema 版本 + 校验命令」 | 后来的人才知道怎么用 |

格式化命令：

```bash
xmllint --format file.xml > tmp && mv tmp file.xml
```

> `xmllint` **没有** `--indent` 选项（会报 `Unknown option --indent`），缩进宽度不可调，
> `--format` 固定 2 空格。需要指定缩进用 `xmllint --pretty 2`（等价）或换 `xmlstarlet fo`（需自行安装）。

注意：`--format` 会重排空白，**混排文本内容的元素可能被改变**，格式化后要重新校验。

## 2. 命名规范

- 元素、属性：**kebab-case**（`deploy-plan`、`created-at`），或全小写单词（`deployPlan`）——**同一份 schema 内必须统一**。
- XML **区分大小写**：`Environment` 与 `environment` 是两个东西，schema 与实例必须逐字匹配。
- 布尔值：`xs:boolean` 接受 `true/false/1/0`，文档里固定写 `true`/`false`。
- 时间：一律 `xs:dateTime`，带时区偏移（`2026-12-28T10:00:00+08:00`），不要用本地时间裸值。
- 命名空间 URI：`https://example.com/schema/<格式名>/<主版本>.<次版本>`。

  > 命名空间 URI 只是个标识符，不会被下载；但它一旦发布就等于契约，**不要随手改**。

- schema 文件名：与根元素对应，`deploy-plan.xsd`；多版本时 `deploy-plan-1.0.xsd`、`deploy-plan-1.1.xsd`。

## 3. 结构设计

### 3.1 属性 vs 子元素

规则：**需要被 XPath 单独定位、需要被 schema 单独校验、需要嵌套 → 用子元素。**

```xml
<!-- 好：label 的 key/value 需要被单独校验和引用 -->
<labels>
  <label key="tier" value="backend"/>
</labels>

<!-- 差：把结构塞进属性值，无法单独校验 -->
<labels="tier=backend,region=internal"/>
```

### 3.2 用枚举代替自由字符串

```xml
<xs:simpleType name="EnvironmentType">
  <xs:restriction base="xs:string">
    <xs:enumeration value="dev"/>
    <xs:enumeration value="staging"/>
    <xs:enumeration value="prod"/>
  </xs:restriction>
</xs:simpleType>
```

比在代码里写 `if env not in ["dev","staging","prod"]` 强得多：**改一处，全链路生效**。

### 3.3 用类型代替字符串

`xs:nonNegativeInteger` 挡住负数，`xs:dateTime` 挡住 `2026-13-45`，`xs:boolean` 挡住 `yes`/`1` 混用。

### 3.4 引用完整性用 xs:key / xs:keyref

```xml
<xs:element name="targets">
  <xs:complexType>
    <xs:attribute name="id" type="xs:ID" use="required"/>
  </xs:complexType>
</xs:element>

<xs:key name="targetKey">
  <xs:selector xpath="targets"/>
  <xs:field xpath="@id"/>
</xs:key>

<xs:keyref name="stageRef" refer="targetKey">
  <xs:selector xpath="stage"/>
  <xs:field xpath="@target"/>
</xs:keyref>
```

这相当于给 XML 加了主键/外键约束。

### 3.5 顺序：能用 choice 就别用 sequence

`xs:sequence` 是**严格有序**的，写错顺序就报错；`xs:choice` 更宽松。
配置类格式通常**顺序无关**更友好；但顺序也要能表达「先 A 再 B」——
这时用显式子元素（如 `stages/step[@id]`）表达流程，而不是靠书写顺序。

### 3.6 深度与宽度

- 嵌套深度控制在 **4 层以内**，超过 4 层人脑就难读了。
- 列表用重复元素 + `id` 标识，而不是靠位置（`targets[1]` 这种 XPath 极脆弱）。
- 超过约 30 个元素的 schema，拆成多个 `xs:include` 文件。

### 3.7 慎用 mixed content

`<note>some <b>bold</b> text</note>`（mixed content）会让解析模型变复杂。
除非是做富文本，否则**用子元素代替行内标记**。

### 3.8 不要用元素名表达「可选」的多种形态

```xml
<!-- 差：同一语义两套元素名 -->
<prodConfig/>
<productionConfig/>

<!-- 好：同一元素 + 枚举区分 -->
<config kind="prod"/>
```

## 4. Schema 的组织与复用

### 4.1 单一事实来源

- schema 与实例**放在同一个仓库、同一个版本**（本仓库的 `examples/deploy/` 就是这个布局）。
- 实例文件里可以写提示 schema 位置（仅作提示，校验器仍需显式指定 schema）：

  ```xml
  <deployPlan xmlns="https://example.com/schema/deploy-plan/1.0"
              xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
              xsi:schemaLocation="https://example.com/schema/deploy-plan/1.0 deploy-plan.xsd">
  ```

### 4.2 拆分与复用

```xml
<!-- common.xsd：公共类型 -->
<xs:schema targetNamespace="https://example.com/schema/common/1.0"
           xmlns:xs="http://www.w3.org/2001/XMLSchema">
  <xs:simpleType name="IdentifierType">
    <xs:restriction base="xs:string">
      <xs:pattern value="[a-z][a-z0-9-]*"/>
    </xs:restriction>
  </xs:simpleType>
</xs:schema>

<!-- deploy-plan.xsd：引用公共类型 -->
<xs:import namespace="https://example.com/schema/common/1.0"
           schemaLocation="common.xsd"/>
```

- 同命名空间拆文件用 `xs:include`；跨命名空间用 `xs:import`。
- **版本不同的 schema 不要互相 include**，各版本各自独立演进。

### 4.3 约束用 pattern 表达命名规范

```xml
<xs:simpleType name="IdentifierType">
  <xs:restriction base="xs:string">
    <xs:pattern value="[a-z][a-z0-9-]{0,62}"/>
  </xs:restriction>
</xs:simpleType>
```

这样「服务名必须小写且以字母开头」这种约定也能机器校验。

## 5. 版本演进

### 5.1 什么是破坏性变更

| 变更 | 破坏性 | 说明 |
| --- | --- | --- |
| 新增**可选**元素 | 否 | 老解析器忽略即可 |
| 新增**可选**属性 | 否 | 同上 |
| 新增枚举值 | 半破坏 | 老代码遇到未知值可能崩 |
| 放宽约束（type 改宽） | 否 | 老实例仍合法 |
| 收紧约束 | 是 | 老实例可能不再合法 |
| 改元素名/属性名 | 是 | |
| 改元素顺序（sequence） | 是 | |
| 必填 → 可选 | 否 | |
| 可选 → 必填 | 是 | |
| 改命名空间 URI | 是 | **最容易被忽略的破坏性变更** |

### 5.2 版本策略

推荐 **命名空间带版本 + 保留旧版本文件**：

```
schema/deploy-plan-1.0.xsd   # targetNamespace .../deploy-plan/1.0
schema/deploy-plan-1.1.xsd   # targetNamespace .../deploy-plan/1.1
```

- 同一主版本内只做**向后兼容**变更（加可选元素/属性）。
- 破坏性变更 → 新主版本（新命名空间），旧版本文件**继续保留**至少一个大版本周期。
- 实例文件里写清楚用的哪个版本（命名空间已经隐含，必要时再加 `version` 属性）。
- schema 文件头写「版本 / 变更摘要 / 兼容范围」。

## 6. 校验的工程化

| 层级 | 工具 | 触发时机 |
| --- | --- | --- |
| 本地编辑 | IDE 插件（VS Code XML Tools）/ `xmllint` | 保存时 |
| 提交前 | pre-commit 钩子 | `git commit` |
| CI | `scripts/validate-xml.sh` + xmllint | 每次 PR |
| 部署前 | 部署工具入口再校验一次（防御纵深） | `deployctl apply` 前 |

原则：**校验必须在服务端/入口再跑一次**，不能只靠 CI——CI 可能被绕过，本地钩子可以被 `--no-verify` 跳过。

## 7. 工具链

| 工具 | 用途 |
| --- | --- |
| `xmllint` | 校验、格式化、XPath（必装） |
| `xmlstarlet` | 更顺手的 XPath / 编辑（`xmlstarlet ed`）——需自行安装 |
| `jing` | 完整 ISO Schematron / RELAX NG 校验——需自行安装 |
| `xsltproc` | XSLT 转换（XML → XML/HTML/文本） |
| VS Code `redhat.vscode-xml` | 编辑期提示 + 校验 |
| `xmllint --c14n` | 规范化，用于签名/比对 |

代码生成（可选）：Java 用 JAXB（`xjc`）、Go 用 `go-xsd`、Python 用 `xmlschema` + `generate`。
schema 稳定后再生成，schema 一变生成物就要重生成。

## 8. 反模式清单

| 反模式 | 后果 | 正确做法 |
| --- | --- | --- |
| 用 DTD 当 schema | XXE 风险、工具链落后 | XSD + Schematron |
| 所有字段都是字符串 | 校验形同虚设 | 用内置类型 + 枚举 |
| 不带命名空间 | 后续扩展无处安放，无法与其他文档合并 | 从第一天就用带版本的命名空间 |
| schema 与实例分离在不同仓库/版本 | 不知道用哪个 schema | 同仓库同版本 |
| 用位置表达语义（`targets[1]`） | 加一个就全错 | 用 `id` |
| 字符串拼接生成 XML | 转义错误、注入 | 用 XML 编码器/库输出 |
| 只在 CI 校验 | 绕过即失效 | 入口再校验一次 |
| 破坏性变更直接改老 schema | 所有存量文件失效 | 新版本并行 |
| 注释里写双连字符 | 整个文件解析失败 | 换写法 |
| 用 `xs:any` 逃避设计 | 校验形同虚设 | 明确定义 |

## 9. 什么时候别用 XML

| 用 XML | 改用别的 |
| --- | --- |
| 需要 schema 校验、跨组织交换、既有工具链 | 内部配置：YAML（可读性）/ JSON（解析性能） |
| 强结构、强约束、多方协作 | 纯数据交换、无需校验：JSON |
| 需要 XSLT / XPath 生态 | 需要注释与可读性：YAML |
| 与 Java/JAXB、SOAP、WSDL 等生态绑定 | — |

判断标准：**「这个格式要不要被机器严格校验、要不要被别人实现」**——
只要答案是「要」，XML + XSD 仍然是最成熟的组合。

下一步：[安全与解析](04-xml-security-and-parsing.md)。
