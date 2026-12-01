"""
Job Spec 的单元测试（零依赖）。

    cd app && python3 -m unittest discover -s tests -v
"""

import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from obflow.errors import ConfigError  # noqa: E402
from obflow.job import load_job  # noqa: E402

APP_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def write_job(obj):
    fd, path = tempfile.mkstemp(suffix=".json")
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(obj, f)
    return path


class TestLoadJob(unittest.TestCase):
    def test_example_file(self):
        p = os.path.join(APP_DIR, "config", "job.example.json")
        spec = load_job(p)
        self.assertEqual(spec.job_name, "onboard-testapi-dev")
        self.assertIn("preflight", spec.steps)
        self.assertTrue(spec.has_cr_source())
        self.assertEqual(spec.cr_source if hasattr(spec, "cr_source") else "inline", "inline")

    def test_inline_cr(self):
        p = write_job({
            "jobName": "j",
            "config": {"targetEnv": "dev"},
            "changeRequest": {"id": "CR-1"},
        })
        spec = load_job(p)
        self.assertEqual(spec.change_request["id"], "CR-1")
        self.assertTrue(spec.has_cr_source())

    def test_unknown_field_rejected(self):
        p = write_job({"jobName": "j", "stpes": []})
        with self.assertRaises(ConfigError):
            load_job(p)

    def test_missing_file(self):
        with self.assertRaises(ConfigError):
            load_job("/nonexistent/job.json")

    def test_bad_json(self):
        fd, path = tempfile.mkstemp(suffix=".json")
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write("{not json")
        with self.assertRaises(ConfigError):
            load_job(path)

    def test_log_and_auth_defaults(self):
        p = write_job({"jobName": "j", "config": {}})
        spec = load_job(p)
        self.assertEqual(spec.auth_mode, "adc")
        self.assertFalse(spec.auth_interactive)
        self.assertEqual(spec.log_name, "obflow")

    def test_cr_url_merged_into_config(self):
        p = write_job({
            "jobName": "j",
            "config": {},
            "changeRequestUrl": "https://example.internal",
            "changeRequestId": "CR-9",
        })
        spec = load_job(p)
        self.assertEqual(spec.config["changeRequestUrl"], "https://example.internal")
        self.assertEqual(spec.config["changeRequestId"], "CR-9")


if __name__ == "__main__":
    unittest.main()
