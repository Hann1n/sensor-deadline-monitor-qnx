#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <sys/neutrino.h>

#define MS UINT64_C(1000000)
#define HEARTBEAT UINT32_C(0x48420001)
struct heartbeat { uint32_t type, seq; uint64_t sent; };
_Static_assert(sizeof(struct heartbeat) == 16, "wire size");

static uint64_t now_ns(void)
{
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) == -1) {
        perror("clock_gettime");
        exit(1);
    }
    return (uint64_t)ts.tv_sec * 1000000000 + ts.tv_nsec;
}
