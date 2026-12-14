---
description: CHERI runtime fault diagnosis protocol — si_code to anti-pattern mapping and debugging tools
globs: "**/*.{c,h,cpp,hpp,cc,cxx,sh,log}"
---

# CHERI Runtime Fault Diagnosis

## Signal Codes

CHERI runtime faults appear as SIGSEGV with these si_code values (Morello Linux; strace shows
`--- SIGSEGV {si_signo=SIGSEGV, si_code=0xa, ...}`). CheriBSD delivers them as SIGPROT instead:

| si_code | Name | Meaning | Every anti-pattern with this signal |
|---------|------|---------|---------------------|
| `0xa` | CHERITAG | Invalid capability tag — pointer derived from an integer, or corrupted in memory | AP01, AP02, AP05, AP12, AP13, AP15, AP16, AP20, AP21, AP22, AP31, AP33, AP34, AP35, AP38, AP39, AP41, AP43, AP44, AP45, AP46, AP52, AP54, AP72, AP78, AP80, AP81, AP82, AP84, AP86, AP87 |
| `0xb` | CHERISEAL | Sealed-capability violation — dereferencing or altering a sealed capability | AP75 |
| `0xc` | CHERIBNDERR | Out-of-bounds — pointer used outside its allocated region | AP06, AP17, AP18, AP23, AP24, AP25, AP26, AP27, AP29, AP45, AP47, AP48, AP53, AP56, AP63, AP65, AP69, AP70, AP72, AP76, AP85 |
| `0xd` | CHERIPERM | Permission violation — e.g. writing through a read-only capability | AP40, AP58, AP60, AP71, AP83 |
| SIGBUS `BUS_ADRALN` | ALIGN | Capability load or store at an address not 16-byte aligned. Not a CHERI si_code, but a CHERI bug on purecap, and counted as a CHERI fault | AP36, AP37, AP52, AP67 |

## Diagnosis Tools

**strace** — capture all faults:
```bash
strace -f -o trace.log ./binary
grep -c 'si_code=0x[abcd]' trace.log   # count CHERI faults (a=TAG b=SEAL c=BNDERR d=PERM)
grep -c 'BUS_ADRALN' trace.log         # count capability-alignment faults (SIGBUS)
```

**GDB** — inspect capabilities:
```bash
/morello/gdb/bin/gdb ./binary
# At fault:
info register c0-c30          # capability registers
p/x $c0                       # inspect specific capability
# Look for: tag=0 (invalid), length mismatch, permission bits
```

## Anti-Pattern Lookup

```bash
bash ${CLAUDE_PLUGIN_ROOT}/skills/cheri-pit/kb-query.sh --pattern AP07
bash ${CLAUDE_PLUGIN_ROOT}/skills/cheri-pit/kb-query.sh --keyword alignment
bash ${CLAUDE_PLUGIN_ROOT}/skills/cheri-pit/kb-query.sh --project nginx
```

## Triage Priority

1. Fix CHERITAG faults first — these indicate fundamentally broken pointer derivation
2. Fix CHERIBNDERR next — often caused by wrong buffer size calculations
3. Fix CHERIPERM last — usually permission or const-correctness issues
