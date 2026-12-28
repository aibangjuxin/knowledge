#!/usr/bin/env python3
"""validate_xml.py —— 用 lxml 做 XSD 校验 + XPath 查询

依赖: pip install lxml

用法:
    python validate_xml.py <file.xml> <schema.xsd> ["<xpath>"]
"""
import sys

from lxml import etree


def _dump(node) -> str:
    """把 XPath 结果渲染成字符串：元素节点输出 XML，文本/属性节点输出原值。"""
    if hasattr(node, "tag"):  # 元素节点
        return etree.tostring(node, encoding="unicode").strip()
    return str(node)  # 字符串结果（_ElementUnicodeResult 等）


def main() -> int:
    if len(sys.argv) < 3:
        print("用法: python validate_xml.py <file.xml> <schema.xsd> [xpath]", file=sys.stderr)
        return 2

    xml_path, xsd_path = sys.argv[1], sys.argv[2]

    # no_network=True 关闭网络访问; resolve_entities=False 关闭实体展开 (防 XXE / billion laughs)
    parser = etree.XMLParser(no_network=True, resolve_entities=False, load_dtd=False)

    try:
        schema = etree.XMLSchema(etree.parse(xsd_path))
    except etree.XMLSchemaParseError as exc:
        print(f"FAIL: schema 解析失败: {exc}", file=sys.stderr)
        return 1

    try:
        doc = etree.parse(xml_path, parser)
    except etree.XMLSyntaxError as exc:
        print(f"FAIL: XML 不是良构: {exc}", file=sys.stderr)
        return 1

    if not schema.validate(doc):
        print(f"FAIL: {xml_path} 未通过 XSD 校验", file=sys.stderr)
        for entry in schema.error_log:
            print(f"  line {entry.line}: {entry.message}", file=sys.stderr)
        return 1

    print(f"OK: {xml_path} 通过 XSD 校验")

    if len(sys.argv) > 3:
        xpath = sys.argv[3]
        # 命名空间感知的 XPath：用文档根元素声明的前缀映射
        ns = {k: v for k, v in doc.getroot().nsmap.items() if k}
        for node in doc.xpath(xpath, namespaces=ns):
            print(f"  {xpath} -> {_dump(node)}")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
