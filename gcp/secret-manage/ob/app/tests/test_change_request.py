"""
change request 校验规则的单元测试（零依赖，python3 -m unittest 即可跑）。

    cd app && python3 -m unittest discover -s tests -v
"""

import json
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from obflow.adapters.change_request import ChangeRequestValidator  # noqa: E402


def good_cr():
    return {
        "id": "CR-1",
        "title": "t",
        "applicant": "u",
        "teamName": "team123",
        "apiName": "testapi",
        "targetEnv": "dev",
        "secrets": [{"name": "k1", "value": "v1"}],
    }


class TestValidator(unittest.TestCase):
    def setUp(self):
        self.v = ChangeRequestValidator()

    def test_ok(self):
        errors, warnings, norm = self.v.validate(good_cr())
        self.assertEqual(errors, [])
        self.assertEqual(norm["keyNameList"], ["k1"])

    def test_missing_required(self):
        cr = good_cr()
        del cr["targetEnv"]
        errors, _, _ = self.v.validate(cr)
        self.assertTrue(any("targetEnv" in e for e in errors))

    def test_bad_env(self):
        cr = good_cr()
        cr["targetEnv"] = "production"
        errors, _, _ = self.v.validate(cr)
        self.assertTrue(any("targetEnv 非法" in e for e in errors))

    def test_bad_secret_name(self):
        cr = good_cr()
        cr["secrets"] = [{"name": "bad name!"}]
        errors, _, _ = self.v.validate(cr)
        self.assertTrue(any("name 非法" in e for e in errors))

    def test_dup_secret(self):
        cr = good_cr()
        cr["secrets"] = [{"name": "k1"}, {"name": "k1"}]
        errors, _, _ = self.v.validate(cr)
        self.assertTrue(any("重复" in e for e in errors))

    def test_empty_value_is_warning_only(self):
        cr = good_cr()
        cr["secrets"] = [{"name": "k1"}]
        errors, warnings, _ = self.v.validate(cr)
        self.assertEqual(errors, [])
        self.assertTrue(warnings)


class TestExampleFile(unittest.TestCase):
    def test_example_passes(self):
        p = os.path.join(
            os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
            "config", "change_request.example.json",
        )
        with open(p, "r", encoding="utf-8") as f:
            cr = json.load(f)
        errors, _, _ = ChangeRequestValidator().validate(cr)
        self.assertEqual(errors, [])


if __name__ == "__main__":
    unittest.main()
