/* rax allocator shim for the standalone reproducer: use plain libc malloc/realloc/free
 * (redis normally routes these through zmalloc; zmalloc is NOT needed to trigger AP84,
 * which proves the defect is in libc, not in redis's allocator wrapper). */
#ifndef RAX_ALLOC_H
#define RAX_ALLOC_H
#include <stdlib.h>
#define rax_malloc malloc
#define rax_realloc realloc
#define rax_free free
#endif
