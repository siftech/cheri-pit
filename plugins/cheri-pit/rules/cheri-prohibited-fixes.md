---
description: Prohibited fix patterns when porting code to CHERI purecap — prevents band-aid patches
globs: "**/*.{c,h,cpp,hpp,cc,cxx}"
---

# Prohibited CHERI Fix Patterns

When fixing CHERI compilation or runtime errors, these approaches are NEVER acceptable:

## Compilation fixes — never do

- **Cast to `void*` or `char*` to silence a warning** — hides real capability type mismatches.
- **Use `#ifdef __CHERI__` to wrap entire functions** — masks behavior differences; creates untestable divergence.
- **Add `-Wno-cheri-*` flags** — suppresses warnings that indicate real pointer safety bugs.
- **Replace pointer arithmetic with integer arithmetic** — destroys capability provenance; creates untagged pointers.
- **Use `__attribute__((may_alias))` as a fix** — hides aliasing violations that indicate structural problems.

## Test fixes — never do

- **Modify test assertions to match broken output** — the test was right; the code is wrong.
- **Skip or disable failing tests** — hiding failures is not fixing them.
- **Reduce test scope** (fewer iterations, smaller inputs, subset of tests) — masks edge cases.
- **Add `|| true` to test commands** — swallows real failures.

## The correct approach

Every fix must address the ROOT CAUSE: wrong type, wrong size assumption, missing provenance, or invalid pointer derivation. Use `kb-query.sh --pattern AP{N}` to find the canonical fix for each anti-pattern.
