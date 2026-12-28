<?xml version="1.0" encoding="UTF-8"?>
<!--
  deploy-policy.sch —— Schematron 规则：表达 XSD 表达不了的跨字段业务约束
  用法: xmllint (noout + schematron) deploy-policy.sch deploy-plan.xml, 详见 README
  兼容性提示（实测 libxml2 2.13.x）:
    1) rule 的 context 里不能带谓词 (predicate)，条件要写进 assert 的 test
    2) pattern 下只支持 rule 子元素 (title / diagnostics 等会被忽略或报错)
    3) libxml2 内置处理器不支持命名空间前缀，XPath 里用 local-name() 代替
       完整 ISO Schematron (jing / iso-schematron-xslt) 则没有这些限制
-->
<schema xmlns="http://purl.oclc.org/dsdl/schematron">
  <pattern id="prod-guard">
    <rule context="/*">
      <assert test="not(//*[local-name()='environment' and text()='prod']) or //*[local-name()='step' and @when='approved']">
        目标包含 prod 环境时, 至少需要一个 when="approved" 的审批步骤
      </assert>
    </rule>
  </pattern>

  <pattern id="replica-guard">
    <rule context="//*">
      <assert test="not(local-name() = 'targets' and *[local-name()='environment' and text()='prod'] and number(*[local-name()='replicas']) &gt; 10)">
        生产环境副本数不得超过 10
      </assert>
    </rule>
  </pattern>
</schema>
