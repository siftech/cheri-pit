#!/usr/bin/env python3
#
# Copyright (c) 2026 Smart Information Flow Technologies, LLC
# SPDX-License-Identifier: MIT
#
# This material is based upon work supported by DARPA and NIWC PAC under Contract
# No. N66001-25-C-4001.
#
# Disclaimer: Any opinions, findings and conclusions or recommendations expressed in
# this material are those of the author(s) and do not necessarily reflect the views of
# DARPA and NIWC PAC.
#
# DISTRIBUTION STATEMENT A. Approved for public release. Distribution is unlimited.
#
"""Schema check for the optional per-port build_timeout / test_timeout fields.

Run:  python3 -m unittest discover -s tests -v
"""
import json
import os
import unittest

import yaml

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), os.pardir))
SCHEMA = os.path.join(REPO, "projects", "schema", "project.schema.json")
# A known-valid project.yaml to layer the timeout fields onto (EXAMPLE passes the corpus gate).
BASE_YAML = os.path.join(REPO, "projects", "EXAMPLE", "project.yaml")


class TestTimeoutSchema(unittest.TestCase):

    def setUp(self):
        try:
            import jsonschema  # noqa: F401
        except ImportError:
            self.skipTest("jsonschema not installed")
        with open(SCHEMA) as fh:
            self.schema = json.load(fh)
        with open(BASE_YAML) as fh:
            self.base = yaml.safe_load(fh)

    def test_base_without_timeouts_is_valid(self):
        import jsonschema
        self.base.pop("build_timeout", None)
        self.base.pop("test_timeout", None)
        jsonschema.validate(self.base, self.schema)   # absent means the default

    def test_valid_durations_accepted(self):
        import jsonschema
        for d in ("2h", "45m", "90s", "1d", "3600"):
            with self.subTest(duration=d):
                jsonschema.validate(dict(self.base, build_timeout=d, test_timeout=d), self.schema)

    def test_bad_durations_rejected(self):
        import jsonschema
        for bad in ("2 hours", "soon", "1h30m", "1.5h", "2H", "", "-5m"):
            with self.subTest(bad=bad):
                with self.assertRaises(jsonschema.ValidationError):
                    jsonschema.validate(dict(self.base, test_timeout=bad), self.schema)


if __name__ == "__main__":
    unittest.main()
