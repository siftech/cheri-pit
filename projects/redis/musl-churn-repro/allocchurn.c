/* Negative control for AP84: pure malloc/realloc/free churn, NO rax, NO redis.
 * Mimics the rax node lifecycle (small chunks realloc-grown then freed, sliding
 * window, millions of ops) WITHOUT rax's specific size-class / compression pattern.
 *
 * Result on musl-purecap: CLEAN at 5,000,000 ops. So arbitrary small-chunk churn
 * does NOT trigger the defect — it specifically requires rax's realloc-grow +
 * node-compression-free churn pattern. This rules out "any heavy churn" and pins
 * the trigger to the rax size-class churn that server.clients_index produces. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

int main(int argc, char **argv) {
    unsigned long iters = (argc > 1) ? strtoul(argv[1], NULL, 10) : 5000000UL;
    unsigned long W = (argc > 2) ? strtoul(argv[2], NULL, 10) : 130UL;

    void **live = calloc(W, sizeof(void*));
    size_t *sz = calloc(W, sizeof(size_t));
    uint64_t rng = 88172645463325252ULL;

    for (unsigned long it = 0; it < iters; it++) {
        rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17;
        unsigned long slot = rng % W;
        if (live[slot] == NULL) {
            size_t s = 16 + (rng % 64);
            live[slot] = malloc(s);
            memset(live[slot], 0xcd, s);
            sz[slot] = s;
        } else {
            if ((rng & 7) == 0) {
                free(live[slot]); live[slot] = NULL; sz[slot] = 0;
            } else {
                size_t ns = sz[slot] + 8 + (rng % 8);
                void *p = realloc(live[slot], ns);
                if (p) { live[slot] = p; sz[slot] = ns; memset(p, 0xcd, ns); }
            }
        }
        if ((it & 0xfffff) == 0) fprintf(stderr, "it=%lu\n", it);
    }
    for (unsigned long i = 0; i < W; i++) free(live[i]);
    free(live); free(sz);
    printf("OK\n");
    return 0;
}
