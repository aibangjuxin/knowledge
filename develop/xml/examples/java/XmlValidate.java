import javax.xml.XMLConstants;
import javax.xml.transform.stream.StreamSource;
import javax.xml.validation.Schema;
import javax.xml.validation.SchemaFactory;
import javax.xml.validation.Validator;
import java.io.File;
import org.xml.sax.SAXException;

/**
 * XmlValidate.java —— 用 JDK 内置的 javax.xml.validation 做 XSD 校验
 *
 * 运行 (JDK 11+ 支持单文件源码直接执行):
 *   java examples/java/XmlValidate.java <file.xml> <schema.xsd>
 */
public class XmlValidate {

    public static void main(String[] args) throws Exception {
        if (args.length < 2) {
            System.err.println("用法: java XmlValidate.java <file.xml> <schema.xsd>");
            System.exit(2);
        }

        File xmlFile = new File(args[0]);
        File xsdFile = new File(args[1]);

        SchemaFactory factory = SchemaFactory.newInstance(XMLConstants.W3C_XML_SCHEMA_NS_URI);

        // 关键安全设置: 关闭外部 DTD / 外部实体访问, 防止 XXE
        factory.setProperty(XMLConstants.ACCESS_EXTERNAL_DTD, "");
        factory.setProperty(XMLConstants.ACCESS_EXTERNAL_SCHEMA, "file");

        Schema schema = factory.newSchema(new StreamSource(xsdFile));
        Validator validator = schema.newValidator();
        validator.setProperty(XMLConstants.ACCESS_EXTERNAL_DTD, "");
        validator.setProperty(XMLConstants.ACCESS_EXTERNAL_SCHEMA, "");

        try {
            validator.validate(new StreamSource(xmlFile));
            System.out.println("OK: " + xmlFile.getName() + " 通过 XSD 校验");
        } catch (SAXException e) {
            System.err.println("FAIL: " + xmlFile.getName() + " 未通过校验");
            System.err.println(e.getMessage());
            System.exit(1);
        }
    }
}
