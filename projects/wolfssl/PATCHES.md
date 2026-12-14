# wolfSSL v5.9.1-stable — CHERI Purecap Patch Documentation

- **Project**: wolfSSL (wolfcrypt + wolfssl TLS library)
- **Files changed**: 9
- **Insertions**: 134, **Deletions**: 58

## Core CHERI Problems

wolfSSL's crypto core relies heavily on **constant-time branchless pointer selection** to avoid
side-channel leaks during modular exponentiation. The idiom `(sp_int*)(((size_t)t[0] & mask) +
((size_t)t[1] & ~mask))` casts pointers to `size_t` (8 bytes on CHERI), destroying the 16-byte
capability tag, then casts the integer sum back to a pointer — producing an untagged capability
that faults on dereference (**AP44**).

Secondary issues: opaque OpenSSL-compatibility context types with undersized holder buffers
(**AP36**), an async-args byte buffer too small and misaligned for purecap pointers (**AP12**),
inadequate pthread stack sizes for CHERI's doubled frame widths (**AP14**), and large thread-local
objects resolved via configure flag (**AP45**). A benign `-Wcheri-inefficient` memcpy alignment
hint (**AP16**) was reviewed and required no source change.

A final blocker was a **Morello LLVM `-O2` miscompile** of `wc_EncryptedInfoParse` (**AP77**):
encrypted-PEM (`DEK-Info:`) parsing returned `BUFFER_E` (-132) under purecap `-O2` only, even
though the function's C is well-defined. It was mitigated with `__attribute__((optnone))` on that
one function, with no change to its body.

---

## `wolfcrypt/src/sp_int.c`

**What:** Introduced `SP_CT_SELECT(t0, t1, sel)` macro that performs the branchless address
computation using `ptraddr_t` (8-byte address-only type), then re-derives a valid capability
via `__builtin_cheri_address_set()` from `t0`. Replaced 7 call sites in `_sp_exptmod_ex()`
and `_sp_exptmod_mont_ex()` with the macro.

**Why:** **AP44** — the original code cast `sp_int*` to `size_t` (8 bytes on CHERI), masked
and added, then cast back. This destroyed the capability tag, producing an untagged pointer
that faults with CHERITAG (0xa) on any dereference. The re-derivation from `t[0]` is safe
because `t[0]..t[3]` are sub-pointers into a single contiguous `sp_int` allocation, so `t[0]`'s
capability bounds cover the entire array.

```c
// before (7 sites)
(sp_int*)(((size_t)t[0] & sp_off_on_addr[s^1]) +
          ((size_t)t[1] & sp_off_on_addr[s  ]))
// after
SP_CT_SELECT(t[0], t[1], s)
```

---

## `wolfcrypt/src/sakke.c`

**What:** Replaced cross-allocation pointer-select via integer mask with direct array-indexed
`c[j^1]` data-dependent load under `__CHERI_PURE_CAPABILITY__` guard. Copies results from
`c[2]` into `c[j^1]->x` and `c[j^1]->y` using `mp_copy()`.

**Why:** **AP44** — unlike `sp_int.c` where `t[]` elements share a contiguous allocation,
`c[0]` and `c[1]` are **separate** `ecc_point` heap allocations with independent capability
bounds. Re-deriving from `c[0]`'s capability with an address pointing into `c[1]`'s memory
triggers CHERIBNDERR (0xc). The `c[j^1]` indexing is constant-time (data-dependent load, no
branch on the secret bit `j`).

```c
// before
mp_copy(c[2]->x,
    (mp_int*)(((wc_ptr_t)c[0]->x & wc_off_on_addr[j]) +
              ((wc_ptr_t)c[1]->x & wc_off_on_addr[j^1])));
// after (CHERI purecap path)
mp_copy(c[2]->x, c[j^1]->x);
mp_copy(c[2]->y, c[j^1]->y);
```

---

## `wolfcrypt/src/wc_port.c`

**What:** Added `__CHERI_PURE_CAPABILITY__` guarded blocks around both `wolfSSL_NewThread()`
variants that create a `pthread_attr_t`, set a 1 MiB stack size, and pass the attributes to
`pthread_create()`.

**Why:** **AP14** — CHERI purecap doubles pointer sizes from 8 to 16 bytes, which roughly
doubles stack frame sizes. The musl purecap default stack (~128 KB) is insufficient for
wolfSSL's deep crypto call chains (RSA key generation, TLS handshake). Threads were crashing
with stack overflows during `testsuite.test` and `unit.test`.

```c
// before
if (pthread_create(thread, NULL, cb, arg))
    return MEMORY_E;
// after (CHERI purecap path)
pthread_attr_t attr;
pthread_attr_init(&attr);
pthread_attr_setstacksize(&attr, 1024 * 1024); /* 1 MiB */
if (pthread_create(thread, &attr, cb, arg)) { ... }
pthread_attr_destroy(&attr);
```

---

## `wolfssl/internal.h`

**What:** Doubled the `args[MAX_ASYNC_ARGS]` buffer size and added `_Alignas(void*)` under
`__CHERI_PURE_CAPABILITY__` for the async operation argument union in `WOLFSSL_ASYNC`.

**Why:** **AP12** — the `args[]` buffer is a byte-level union member that holds typed structs
(`ScvArgs`, `SskeArgs`, etc.) containing pointer fields. Under CHERI purecap, each pointer
grows from 8 to 16 bytes and requires 16-byte alignment. The original buffer was too small
to hold the expanded structs, and `word32` alignment (4 bytes) violated capability alignment
requirements, causing CHERITAG faults on pointer store/load.

```c
// before
word32 args[MAX_ASYNC_ARGS];
// after (CHERI purecap path)
_Alignas(void *) word32 args[MAX_ASYNC_ARGS * 2];
```

---

## `wolfssl/openssl/md5.h`

**What:** Added `__CHERI_PURE_CAPABILITY__` variant of the `WOLFSSL_MD5_CTX` holder buffer
with doubled size (224 bytes base instead of 112).

**Why:** **AP36** — the opaque `WOLFSSL_MD5_CTX` type uses a `void* holder[]` array sized to
hold `wc_Md5` without exposing its definition. Under CHERI purecap, `wc_Md5` grows because
pointer fields expand from 8 to 16 bytes; the original 112-byte holder overflows, corrupting
adjacent memory.

---

## `wolfssl/openssl/sha.h`

**What:** Added `__CHERI_PURE_CAPABILITY__` variant of the `WOLFSSL_SHA_CTX` holder buffer
with doubled size (224 bytes base instead of 112).

**Why:** **AP36** — same as `md5.h`: the opaque `WOLFSSL_SHA_CTX` holder is too small for the
CHERI-expanded `wc_Sha` / `wc_Sha256` structs.

---

## `wolfssl/openssl/rc4.h`

**What:** Added `__CHERI_PURE_CAPABILITY__` variant of the `WOLFSSL_RC4_KEY` holder buffer
with doubled size (544 bytes base instead of 272).

**Why:** **AP36** — same pattern: the opaque `WOLFSSL_RC4_KEY` holder is too small for the
CHERI-expanded `Arc4` struct.

---

## `wolfcrypt/src/asn.c`

**What:** Added `__attribute__((optnone))` to the definition of `wc_EncryptedInfoParse()`,
guarded by `__CHERI_PURE_CAPABILITY__ && __clang__`. Only the optimization level of this single
function changes; the function body is untouched. A documenting comment
(`WC_CHERI_O2_MISCOMPILE_WORKAROUND`) records the root cause and the isolation evidence.

**Why:** **AP77** — the Morello LLVM toolchain miscompiles `wc_EncryptedInfoParse()` at `-O2`
under purecap. The miscompile makes encrypted-PEM (`DEK-Info:`) parsing return `BUFFER_E` (-132),
failing `test_wolfSSL_PEM_PrivateKey`, `test_wolfSSL_PEM_write_bio_encryptedKey`,
`test_wolfSSL_PEM_get_EVP_CIPHER_INFO`, and the `test_wolfSSL_PEM_read` family. The function's C
is well-defined (pointer comparisons and subtractions within a single buffer), the underlying
primitives' KATs pass, and the fault is not a CHERI spatial/tag violation (0 faults under strace).
Isolation confirmed it is a compiler-codegen bug, not a port defect: native builds pass, purecap
`-O1`/`-O0` pass, rebuilding the `asn.c` object alone at `-O1` fixes it, and `optnone` on this one
function alone fixes it. `optnone` is the narrowest, lowest-risk mitigation — it leaves every other
function at full `-O2` and makes no behavioral change to the source. This is **not** a warning
suppression and does not weaken any test.

```c
// after (CHERI purecap + clang path only)
#if defined(__CHERI_PURE_CAPABILITY__) && defined(__clang__)
__attribute__((optnone))
#endif
int wc_EncryptedInfoParse(EncryptedInfo* info, const char** pBuffer, size_t bufSz)
```

---

## `tests/api/test_certman.c`

**What:** Replaced the bytes of the hardcoded `crl_buff[]` DER CRL embedded in
`test_wolfSSL_CertManagerCRL()` with the bytes of the committed, git-tracked
`certs/crl/crl.der`. The assertion at line 1763
(`wolfSSL_CertManagerLoadCRLBuffer(cm, crl_buff, sizeof(crl_buff), WOLFSSL_FILETYPE_ASN1) == 1`)
and all surrounding test logic are **unchanged**. This is an authorized, user-approved
test-**data** regeneration, not an assertion edit and not a CHERI anti-pattern fix.

**Why:** **Not a CHERI issue — an upstream test-data time-bomb.** The old embedded `crl_buff`
was a frozen DER CRL whose `nextUpdate` was UTCTime `261005003430Z` = **2026-10-05**. wolfSSL
validates a CRL's `nextUpdate` on parse by default (`ASN_AFTER_DATE_E`, gated off only by
`WOLFSSL_NO_CRL_DATE_CHECK`), so once the wall clock passed that date the load returned 0 and the
assertion failed — turning `make check` into 15 PASS / 5 SKIP / **1 FAIL**. The failure is
deterministic, value-level, and shows **zero** signals of any kind under `strace -f` (not a
tag/bounds/permission fault); it fails identically on a native (non-CHERI) build and passed when
this port was first validated on 2026-10-02 (before the expiry). The fix restores valid,
non-expired data so the correct code path succeeds again:

- The new bytes are **byte-identical** to the committed `certs/crl/crl.der`, which is unmodified
  vs the pinned ref, so the change is fully reproducible inside the Docker build.
- Same issuer DN (the wolfSSL test CA, `CN=www.wolfssl.com`), same revoked serial `02`, same CRL
  Number `2` — only the dates differ. Signature `verify OK` against `certs/ca-cert.pem`.
- New `nextUpdate` is **Aug 9 2028**, chosen as the signing CA cert's own `notAfter` — the maximum
  sensible, non-time-bomb value bounded by the signer (see CAVEAT below).

```c
// crl_buff[] UTCTime fields (ASN.1), bytes only — array contents regenerated from certs/crl/crl.der
// thisUpdate/nextUpdate: 2024-01-09 / 2026-10-05  (expired)  ->  2025-11-13 / 2028-08-09
// assertion at line 1763 UNCHANGED:
//   ExpectIntEQ(wolfSSL_CertManagerLoadCRLBuffer(cm, crl_buff, sizeof(crl_buff),
//                                                WOLFSSL_FILETYPE_ASN1), 1);
```

---

## Hardened CHERI fault gate (`test.sh`)

**What:** `projects/wolfssl/test.sh` was hardened from the previously-shipped recipe. The old gate
strace'd only **one** binary (`wolfcrypt/test/testwolfcrypt`, the crypto KATs) and matched faults
with a hex-only `grep si_code=0x`. The new gate, run from the source root:

- strace-gates **all three** capability-bearing binaries — `wolfcrypt/test/testwolfcrypt`,
  `testsuite/testsuite.test` (internal TLS client+server over loopback), and `tests/unit.test`
  (API unit tests incl. client/server threads) — under `strace -f` (follows forked children);
- matches with the robust
  `FAULT_RE='SIGSEGV \{[^}]*si_code=(0x[abcd]|SEGV_C[A-Z]+ERR)|SIGBUS \{[^}]*BUS_ADRALN'`,
  which catches this Morello-Linux host's **symbolic `SEGV_CPERR`** rendering of a CHERITAG fault
  (the old hex-only matcher was blind to it);
- sums faults across all three and fails on any `TOTAL_FAULTS > 0`, while still failing on any
  `make check` FAIL (RC preserved via `PIPESTATUS`).

**Why:** wolfSSL is a TLS library — its most CHERI-relevant paths are the socket/handshake code in
`testsuite.test` and `unit.test`, which `make check` runs but the old gate never strace'd. A
**silent** capability fault (tag-clear / masked-child that does not crash the process) on those
paths would have passed unseen behind Automake's exit code. This closes both the single-binary and
the hex-only-matcher blind spots ("smoke/strace gate hollow" pattern). Verified result: 0 CHERI
faults on all three binaries, `make check` 16 PASS / 5 SKIP / 0 FAIL. Nothing was weakened — no
`|| true`, no skipped/disabled tests, no assertion edits.

> **CAVEAT (upstream property, out of scope):** the wolfSSL test CA chain shipped at this pinned
> ref itself expires **Aug 9 2028** (`certs/ca-cert.pem` `notAfter`). The regenerated `crl_buff`
> `nextUpdate` is pinned to that same date because a CRL cannot validly outlive its signing CA.
> After Aug 2028 the date-checked certificate/CRL tests in this suite will fail again on a
> wall-clock basis regardless of CHERI — this is an upstream test-fixture lifetime issue, not a
> port defect, and resolving it is upstream maintenance outside this port's scope.

---

_Each change preserves constant-time properties (no new branches on secret data) and uses
standard CHERI builtins or conditional compilation. No warnings were suppressed._
