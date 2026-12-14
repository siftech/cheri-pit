/* Minimal redisassert.h stub for the standalone reproducer so rax.c can be compiled
 * outside the redis tree. (redis's real redisassert.h pulls in server internals.) */
#ifndef __REDIS_ASSERT_H__
#define __REDIS_ASSERT_H__
#include <assert.h>
#include <stdlib.h>
#define panic(...) abort()
#define redis_unreachable abort
#endif
