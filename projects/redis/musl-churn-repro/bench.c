/* Standalone reproducer for the musl-purecap mallocng/mallocmap small-chunk-churn
 * metadata-loss defect (CHERI AP84). See README.md.
 *
 * This mimics redis server.clients_index exactly: an 8-byte integer key (client id)
 * mapped to a small heap blob (the client object), with high-rate insert/remove under
 * a sliding window so that raxRemove's node-compression free path (rax.c) churns
 * small same-size chunks. On musl-purecap (both 1.8.1 and 1.9.0) this crashes inside
 * __libc_realloc/__libc_free with SIGSEGV si_code=SEGV_CPERR (CHERITAG 0xa), si_addr=NULL
 * — the allocator's deliberate "mallocmap_find() returned 0" NULL-capability-store trap,
 * i.e. the allocator lost the map entry for a genuinely-live, correctly-bounded, tagged
 * chunk. The identical program built native (glibc) runs millions of iterations clean.
 *
 * Requires rax.c and rax.h copied from the redis checkout at the pinned ref (see build.sh).
 * No redis, no zmalloc, no fork, no replica — pure rax churn is sufficient to trigger.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include "rax.h"

int main(int argc, char **argv) {
    unsigned long iters = (argc > 1) ? strtoul(argv[1], NULL, 10) : 2000000UL;
    unsigned long window = (argc > 2) ? strtoul(argv[2], NULL, 10) : 64UL;

    rax *rt = raxNew();
    if (!rt) { fprintf(stderr, "raxNew failed\n"); return 2; }

    /* Parallel arrays of the blobs we handed rax as data, so each is freed exactly
     * once on key removal (mimics freeClient freeing the client after unlinkClient). */
    void **blobs = calloc(window + 2, sizeof(void*));
    uint64_t *ids = calloc(window + 2, sizeof(uint64_t));

    unsigned long live = 0;
    uint64_t next = 1;
    unsigned long removed = 0, inserted = 0;

    for (unsigned long it = 0; it < iters; it++) {
        uint64_t id = next++;                        /* monotonic client id, like redis */
        void *blob = malloc(48 + (it & 15));         /* small client-sized chunk */
        memset(blob, 0xab, 48);
        int ok = raxInsert(rt, (unsigned char*)&id, sizeof(id), blob, NULL);
        if (!ok && errno == ENOMEM) { fprintf(stderr,"insert oom\n"); return 2; }
        unsigned long slot = live % (window + 2);
        blobs[slot] = blob; ids[slot] = id; live++;
        inserted++;

        if (live > window) {                         /* sliding window => churn */
            unsigned long oslot = (live - window - 1) % (window + 2);
            uint64_t oid = ids[oslot];
            void *old = NULL;
            int r = raxRemove(rt, (unsigned char*)&oid, sizeof(oid), &old);
            if (r) { free(blobs[oslot]); blobs[oslot] = NULL; removed++; }
            else fprintf(stderr, "remove miss id=%llu\n", (unsigned long long)oid);
        }
        if ((it & 0x3ffff) == 0)
            fprintf(stderr, "it=%lu nele=%llu nnodes=%llu\n", it,
                    (unsigned long long)rt->numele, (unsigned long long)rt->numnodes);
    }
    fprintf(stderr, "DONE iters=%lu inserted=%lu removed=%lu numele=%llu\n",
            iters, inserted, removed, (unsigned long long)rt->numele);
    raxFree(rt);
    free(blobs); free(ids);
    printf("OK\n");
    return 0;
}
