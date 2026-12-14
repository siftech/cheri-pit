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

"""Single source of cheri-pit port validation logic.

`validate_one()` is the authoritative per-port gate. It is imported by
`validate_projects.py` (corpus/CI loop) and executed directly by the plugin's
`validate-port.sh` (finalizer author-time + PostToolUse hook write-time). Keeping the
logic here means all three call sites enforce exactly the same rules.

Checks per port:
  - project.yaml validates against project.schema.json
  - project.yaml `name` == directory name
  - every cited anti-pattern id exists in the guide
  - all 7 recipe files present
  - `install.sh` present <=> `kind: library`, and every declared dep has a provider
  - NO stray *-scout-*.md left in the directory
  - port-notes.md YAML header validates against port-notes.schema.json
  - port-notes header `pinned_ref` == project.yaml `upstream.ref` (resolved SHA agreement)
  - port-notes header `guide_version` == project.yaml `guide_version`, when both are present
  - project.yaml `ported_with` == `cheri-pit@<port-notes plugin_version>`, when both are present

Usage:
  python3 scripts/ci/validate_port.py <target-name|projects/path>   # full per-port gate
  python3 scripts/ci/validate_port.py --file <path>                 # single-artifact schema check
  (exit 0 = valid, 1 = invalid, 2 = usage/environment error)

The --file mode is the lightweight write-time check used by the PostToolUse hook: it validates
just the schema of the artifact that was written (project.yaml OR a port-notes.md header),
without the completeness/xref checks that only make sense once a port is finalized.
"""
import hashlib
import json
import re
import sys
from pathlib import Path

import yaml
import jsonschema

ROOT = Path(__file__).resolve().parents[2]
PROJECTS = ROOT / "projects"
SCHEMA_DIR = PROJECTS / "schema"
GUIDE_SRC = ROOT / "guide" / "src"

RECIPE_FILES = ("Dockerfile", "cherilinux.patch", "build.sh", "test.sh", "PATCHES.md", "port-notes.md")

# The subset of recipe files whose content defines what a port actually builds/tests. The
# validation recipe_hash is taken over these + upstream.ref, so any change to what ships
# invalidates a stale `ported` verdict. Deliberately EXCLUDES project.yaml (which carries
# `status` and the `validation` block itself, so it must not feed its own hash) and PATCHES.md /
# port-notes.md (documentation, not build inputs).
RECIPE_HASH_FILES = ("Dockerfile", "cherilinux.patch", "build.sh", "test.sh")


def compute_recipe_hash(entry: Path) -> str:
    """Canonical SHA-256 of the shipped recipe: upstream.ref plus the ordered per-file SHA-256 of
    RECIPE_HASH_FILES. The single source of the hash — imported by both the corpus gate and the
    CI record step (scripts/ci/record_validation.py) so the written and checked hashes can't drift.
    """
    h = hashlib.sha256()
    try:
        doc = yaml.safe_load((entry / "project.yaml").read_text()) or {}
    except (OSError, yaml.YAMLError):
        doc = {}
    ref = (doc.get("upstream") or {}).get("ref", "")
    h.update(f"ref:{ref}\n".encode())
    for fname in RECIPE_HASH_FILES:
        fp = entry / fname
        digest = hashlib.sha256(fp.read_bytes()).hexdigest() if fp.exists() else "MISSING"
        h.update(f"{fname}:{digest}\n".encode())
    return h.hexdigest()

_FRONT_MATTER = re.compile(r"\A---\r?\n(.*?)\r?\n---\r?\n", re.DOTALL)


def load_schema(name: str) -> dict:
    return json.loads((SCHEMA_DIR / name).read_text())


def guide_ap_ids() -> set:
    ids = set()
    for chapter in GUIDE_SRC.glob("anti-patterns-*.md"):
        for m in re.finditer(r"^## (AP\d{2,}):", chapter.read_text(), re.MULTILINE):
            ids.add(m.group(1))
    return ids


def parse_front_matter(md_path: Path):
    """Return the parsed YAML front-matter dict, or None if absent/malformed."""
    m = _FRONT_MATTER.match(md_path.read_text())
    if not m:
        return None
    try:
        return yaml.safe_load(m.group(1))
    except yaml.YAMLError:
        return None


def validate_one(entry: Path, known_aps: set, project_schema: dict, portnotes_schema: dict) -> list:
    """Validate a single projects/<name>/ directory. Returns a list of error strings (empty = valid)."""
    errors = []
    name = entry.name
    is_example = name == "EXAMPLE"

    # --- project.yaml ---
    pyaml = entry / "project.yaml"
    if not pyaml.exists():
        errors.append(f"{name}: missing project.yaml")
    else:
        try:
            doc = yaml.safe_load(pyaml.read_text())
        except yaml.YAMLError as e:
            errors.append(f"{name}: project.yaml YAML parse error: {e}")
            doc = None
        if doc is not None:
            try:
                jsonschema.validate(doc, project_schema)
            except jsonschema.ValidationError as e:
                errors.append(f"{name}: project.yaml schema: {e.message} (at {'/'.join(map(str, e.path))})")
                doc = None
        # EXAMPLE is the annotated template: schema-only, skip the real-port checks.
        if doc is not None and not is_example:
            if doc.get("name") != name:
                errors.append(f"{name}: project.yaml name '{doc.get('name')}' != directory '{name}'")
            for ap in doc.get("anti_patterns", []):
                if ap not in known_aps:
                    errors.append(f"{name}: anti_pattern {ap} not found in guide")
            for f in RECIPE_FILES:
                if not (entry / f).exists():
                    errors.append(f"{name}: missing recipe file {f}")

            # V2 — `ported` implies validated. The finalizer writes `status: wip`; only the
            # validation gate (CI) may flip it to `ported`, and only by recording a `validation`
            # block whose recipe_hash still recomputes. A stale hash means the shipped recipe
            # changed after validation, so the `ported` claim is no longer trustworthy.
            if doc.get("status") == "ported":
                v = doc.get("validation")
                if not v:
                    errors.append(
                        f"{name}: status 'ported' requires a validation record. The finalizer writes "
                        f"'wip'; the CI docker-build gate earns 'ported' (see scripts/ci/record_validation.py)."
                    )
                else:
                    if v.get("verdict") != "success":
                        errors.append(f"{name}: status 'ported' but validation.verdict != 'success'")
                    expected = compute_recipe_hash(entry)
                    if v.get("recipe_hash") != expected:
                        errors.append(
                            f"{name}: validation.recipe_hash is stale — the recipe changed since "
                            f"validation (expected {expected[:12]}…). Re-validate to earn 'ported'."
                        )

            # V3 — provider marker + declared deps resolve. `install.sh` is the library marker
            # (the base bakes such recipes into /opt/cheri-deps/recipes/, resolved by build-dep.sh):
            # it must agree with `kind`, and every declared dep must have a provider.
            has_install = (entry / "install.sh").exists()
            kind = doc.get("kind", "application")
            if has_install and kind != "library":
                errors.append(f"{name}: ships install.sh but kind != 'library' (install.sh is the library/provider marker)")
            if kind == "library" and not has_install:
                errors.append(f"{name}: kind 'library' but no install.sh (a library must ship the install step build-dep.sh runs)")
            for dep in doc.get("deps", []):
                tarball_provider = ROOT / "infra" / "deps" / f"build-{dep}.sh"
                library_provider = PROJECTS / dep / "install.sh"
                if not tarball_provider.exists() and not library_provider.exists():
                    errors.append(
                        f"{name}: dep '{dep}' has no provider — need infra/deps/build-{dep}.sh "
                        f"or a library port projects/{dep}/ with an install.sh"
                    )

    # --- no stray scout artifacts ---
    strays = sorted(p.name for p in entry.glob("*-scout-*.md"))
    if strays:
        errors.append(f"{name}: stray scout artifacts not cleaned up: {', '.join(strays)}")

    # --- port-notes.md header ---
    notes = entry / "port-notes.md"
    header = None
    if notes.exists():
        header = parse_front_matter(notes)
        if header is None:
            errors.append(f"{name}: port-notes.md has no parseable YAML front-matter header")
        else:
            try:
                jsonschema.validate(header, portnotes_schema)
            except jsonschema.ValidationError as e:
                errors.append(f"{name}: port-notes header schema: {e.message} (at {'/'.join(map(str, e.path))})")
    elif not is_example:
        errors.append(f"{name}: missing port-notes.md")

    # --- pinned_ref agreement (resolved SHA must match across files) ---
    if not is_example and pyaml.exists() and header is not None:
        try:
            pdoc = yaml.safe_load(pyaml.read_text())
            upstream_ref = (pdoc or {}).get("upstream", {}).get("ref")
            pinned = header.get("pinned_ref")
            if upstream_ref and pinned and upstream_ref != pinned:
                errors.append(
                    f"{name}: pinned_ref mismatch — port-notes '{pinned}' != project.yaml upstream.ref '{upstream_ref}'"
                )
            yaml_gv = (pdoc or {}).get("guide_version")
            header_gv = header.get("guide_version")
            if yaml_gv and header_gv and str(yaml_gv) != str(header_gv):
                errors.append(
                    f"{name}: guide_version mismatch — port-notes '{header_gv}' != project.yaml '{yaml_gv}'"
                )
            # ported_with is provenance: the finalizer copies it verbatim from provenance.sh,
            # which derives it from the port-notes plugin_version recorded at setup. When both
            # are present they must agree, so a hand-edit or a stale template default can't drift.
            # Ports made before plugin_version existed have no header field and are exempt.
            yaml_pw = (pdoc or {}).get("ported_with")
            header_pv = header.get("plugin_version")
            if yaml_pw and header_pv and str(yaml_pw) != f"cheri-pit@{header_pv}":
                errors.append(
                    f"{name}: ported_with mismatch — project.yaml '{yaml_pw}' != "
                    f"'cheri-pit@{header_pv}' from port-notes plugin_version"
                )
        except yaml.YAMLError:
            pass  # already reported above

    return errors


def validate_file(path: Path) -> list:
    """Lightweight single-artifact schema check for the write-time hook. Validates just the
    schema of the file that was written; no completeness/xref/agreement checks."""
    errors = []
    name = path.parent.name
    if path.name == "project.yaml":
        try:
            doc = yaml.safe_load(path.read_text())
            jsonschema.validate(doc, load_schema("project.schema.json"))
        except yaml.YAMLError as e:
            errors.append(f"{name}/project.yaml: YAML parse error: {e}")
        except jsonschema.ValidationError as e:
            errors.append(f"{name}/project.yaml: schema: {e.message} (at {'/'.join(map(str, e.path))})")
    elif path.name == "port-notes.md":
        header = parse_front_matter(path)
        if header is None:
            errors.append(f"{name}/port-notes.md: no parseable YAML front-matter header")
        else:
            try:
                jsonschema.validate(header, load_schema("port-notes.schema.json"))
            except jsonschema.ValidationError as e:
                errors.append(f"{name}/port-notes.md: header schema: {e.message} (at {'/'.join(map(str, e.path))})")
    return errors


HANDOFF_SCHEMAS = {"plan", "triage-partition", "errors-by-file", "preflight", "ap-sites"}

# The handoff schemas that carry anti-pattern citations, and the array each keeps them under.
# The schemas constrain only the SHAPE of an id (`^AP[0-9]{2,}$`), so `AP99` used to validate
# cleanly here while the very same id in project.yaml was rejected by the guide cross-check in
# validate_one(). That asymmetry mattered: a constrained build-fixer is told to fix only its
# assigned AP categories and skip everything else, so a nonexistent or wrong id silently drops
# real errors. These files now get the same existence xref.
# schema name -> (array property, field on each item holding the id(s)). The field is a list
# for the triage handoffs and a bare string for ap-sites; both shapes are handled below.
HANDOFF_AP_CONTAINERS = {
    "errors-by-file": ("files", "ap_categories"),
    "triage-partition": ("partitions", "ap_categories"),
    "ap-sites": ("sites", "ap"),
}


def handoff_ap_ids(doc: dict, schema_name: str) -> set:
    """Every anti-pattern id cited in a (schema-valid) handoff document."""
    spec = HANDOFF_AP_CONTAINERS.get(schema_name)
    if spec is None:
        return set()
    key, field = spec
    ids = set()
    for item in (doc.get(key) or []):
        value = item.get(field)
        if isinstance(value, str):
            ids.add(value)
        elif isinstance(value, list):
            ids.update(value)
    return ids


def main(argv) -> int:
    if len(argv) == 4 and argv[1] == "--handoff":
        schema_name, path = argv[2], Path(argv[3])
        if schema_name not in HANDOFF_SCHEMAS:
            print(f"ERROR: unknown handoff schema '{schema_name}' (expected one of {sorted(HANDOFF_SCHEMAS)})", file=sys.stderr)
            return 2
        if not path.is_file():
            print(f"ERROR: handoff file not found: {path}", file=sys.stderr)
            return 1
        try:
            doc = json.loads(path.read_text())
            jsonschema.validate(doc, load_schema(f"{schema_name}.schema.json"))
        except json.JSONDecodeError as e:
            print(f"VALIDATION FAILED: {path}: JSON parse error: {e}", file=sys.stderr)
            return 1
        except jsonschema.ValidationError as e:
            print(f"VALIDATION FAILED: {path}: schema: {e.message} (at {'/'.join(map(str, e.path))})", file=sys.stderr)
            return 1
        if schema_name in HANDOFF_AP_CONTAINERS:
            known_aps = guide_ap_ids()
            if not known_aps:
                print("ERROR: no anti-pattern ids found in guide/src/anti-patterns-*.md",
                      file=sys.stderr)
                return 2
            unknown = sorted(handoff_ap_ids(doc, schema_name) - known_aps)
            if unknown:
                field = HANDOFF_AP_CONTAINERS[schema_name][1]
                print(f"VALIDATION FAILED: {path}: {field} not found in guide: "
                      f"{', '.join(unknown)}", file=sys.stderr)
                return 1
        print(f"valid: {path} ({schema_name})")
        return 0

    if len(argv) == 3 and argv[1] == "--file":
        path = Path(argv[2])
        if not path.is_file():
            print(f"ERROR: not a file: {path}", file=sys.stderr)
            return 2
        if path.name not in ("project.yaml", "port-notes.md"):
            return 0  # not a validated artifact — nothing to do
        errors = validate_file(path)
        if errors:
            print(f"VALIDATION FAILED: {path}", file=sys.stderr)
            for e in errors:
                print(f"  - {e}", file=sys.stderr)
            return 1
        print(f"valid: {path}")
        return 0

    if len(argv) != 2:
        print(__doc__)
        return 2
    arg = argv[1]
    entry = Path(arg)
    if not entry.is_absolute():
        # accept a bare target name or a projects/<name> path
        entry = (ROOT / arg) if arg.startswith("projects/") else (PROJECTS / arg)
    if not entry.is_dir():
        print(f"ERROR: not a directory: {entry}", file=sys.stderr)
        return 2

    known_aps = guide_ap_ids()
    if not known_aps:
        print("ERROR: no anti-pattern ids found in guide/src/anti-patterns-*.md", file=sys.stderr)
        return 2

    errors = validate_one(entry, known_aps, load_schema("project.schema.json"),
                          load_schema("port-notes.schema.json"))
    if errors:
        print(f"VALIDATION FAILED: {entry.name}", file=sys.stderr)
        for e in errors:
            print(f"  - {e}", file=sys.stderr)
        return 1
    print(f"valid: {entry.name}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
