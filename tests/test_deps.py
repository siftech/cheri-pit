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
"""Assert the base image provides everything the plugin shells out to.

The plugin's hooks and skill scripts invoke jq (18 call sites), python3 (14), git, strace and
others, and nothing declared that anywhere. It works today only because infra/base/Dockerfile
happens to apt-install them. Trim that list and the failure is silent and remote from its cause:
a hook whose `jq` call yields empty string exits 0 and does nothing, which is exactly the
silent-failure shape this codebase keeps producing.

These tests cost nothing at runtime and turn "undeclared dependency" into "CI failure".

Run:  python3 -m unittest discover -s tests -v
"""
import io
import os
import re
import unittest

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), os.pardir))
PLUGIN = os.path.join(REPO, "plugins", "cheri-pit")
BASE_DOCKERFILE = os.path.join(REPO, "infra", "base", "Dockerfile")

# Shipped by coreutils/util-linux/bash in any Debian base; not worth pinning in the apt list.
ASSUMED_PRESENT = {
    "grep", "sed", "awk", "cat", "head", "tail", "cut", "tr", "sort", "uniq", "wc", "find",
    "basename", "dirname", "mkdir", "rm", "cp", "mv", "chmod", "ls", "printf", "echo", "test",
    "flock", "mktemp", "xargs", "env", "bash", "sh", "diff", "seq", "stat", "date", "tee",
}
# Deliberately NOT checked: docker (host-provided via the DooD socket), mdbook (dev image only),
# shellcheck (CI only), and the Morello toolchain (baked into the SDK layer, not apt).
NOT_APT_PROVIDED = {"docker", "mdbook", "shellcheck", "morello_elf", "claude"}

INVOKED = re.compile(
    r"(?<![\w./-])(jq|python3|git|strace|curl|wget|patch|file|readelf|objdump)(?![\w./-])")


def read_text(path):
    with io.open(path, encoding="utf-8") as fh:
        return fh.read()


def shell_sources():
    out = []
    for sub in ("hooks", os.path.join("skills", "cheri-pit")):
        d = os.path.join(PLUGIN, sub)
        for name in sorted(os.listdir(d)):
            if name.endswith(".sh"):
                out.append(os.path.join(d, name))
    return out


def apt_packages():
    """Package tokens from the base image's apt-get install block."""
    text = read_text(BASE_DOCKERFILE)
    m = re.search(r"apt-get update && apt-get install -y \\\n(.*?)\n\s+&&", text, re.DOTALL)
    if not m:
        raise AssertionError("could not locate the apt-get install block in infra/base/Dockerfile")
    return {ln.strip().rstrip(" \\").strip() for ln in m.group(1).split("\n") if ln.strip()}


class TestRuntimeDependencies(unittest.TestCase):

    def test_every_invoked_binary_is_installed_or_assumed(self):
        pkgs = apt_packages()
        missing = {}
        for path in shell_sources():
            src = read_text(path)
            # strip comments so prose mentioning a tool does not count as a dependency
            code = "\n".join(l.split("#", 1)[0] for l in src.split("\n"))
            for tool in set(INVOKED.findall(code)):
                if tool in ASSUMED_PRESENT or tool in NOT_APT_PROVIDED or tool in pkgs:
                    continue
                missing.setdefault(tool, []).append(os.path.basename(path))
        self.assertEqual(missing, {},
                         "plugin scripts invoke tools the base image does not install: "
                         f"{missing}. Add them to infra/base/Dockerfile or the assumed set.")

    def test_jq_is_installed(self):
        """18 call sites. Without it every hook's payload parse yields '' and exits 0 silently."""
        self.assertIn("jq", apt_packages())

    def test_python3_is_installed(self):
        self.assertIn("python3", apt_packages())

    def test_python_validation_modules_are_installed(self):
        """validate_port.py imports both; convergence.py and record-metric.py import yaml.

        These were missing from the image entirely until recently, which made the finalize gate
        read ModuleNotFoundError as 'port invalid' and the write-time hook emit a fake schema
        violation containing a Python traceback.
        """
        pkgs = apt_packages()
        for mod in ("python3-yaml", "python3-jsonschema"):
            self.assertIn(mod, pkgs, f"{mod} missing from infra/base/Dockerfile")

    def test_dev_image_inherits_the_base(self):
        """If dev stopped deriving from the base it would silently lose all of the above."""
        dev = io.open(os.path.join(REPO, "infra", "dev", "Dockerfile"), encoding="utf-8").read()
        self.assertRegex(dev, r"FROM \$\{CHERI_LINUX_IMAGE",
                         "infra/dev no longer builds FROM the base image")


class TestReferencedFilesExist(unittest.TestCase):
    """Prompts that name a file which does not exist are instructions an agent cannot follow.

    cheri-planner.md referenced a prepare.sh.tmpl for months after the prepare/patch/revert
    scripts were removed from the workflow.
    """

    def prompt_files(self):
        out = []
        for root, _, files in os.walk(PLUGIN):
            for f in files:
                if f.endswith(".md"):
                    out.append(os.path.join(root, f))
        return out

    def test_every_referenced_template_exists(self):
        tmpl_dir = os.path.join(PLUGIN, "skills", "cheri-pit", "templates")
        have = set(os.listdir(tmpl_dir))
        missing = {}
        for p in self.prompt_files():
            for ref in set(re.findall(r"([A-Za-z0-9_.-]+\.tmpl)",
                                      read_text(p))):
                if ref not in have:
                    missing.setdefault(ref, []).append(os.path.basename(p))
        self.assertEqual(missing, {}, f"prompts reference nonexistent templates: {missing}")

    def test_every_referenced_skill_script_exists(self):
        skills = os.path.join(PLUGIN, "skills", "cheri-pit")
        have = set(os.listdir(skills))
        missing = {}
        for p in self.prompt_files():
            text = read_text(p)
            for ref in set(re.findall(r"skills/cheri-pit/([A-Za-z0-9_.-]+\.(?:sh|py))", text)):
                if ref not in have:
                    missing.setdefault(ref, []).append(os.path.basename(p))
        self.assertEqual(missing, {}, f"prompts reference nonexistent scripts: {missing}")


if __name__ == "__main__":
    unittest.main()
