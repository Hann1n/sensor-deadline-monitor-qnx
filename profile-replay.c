#include "classifier.h"
#include "profile.h"

int main(int argc, char **argv)
{
    struct profile p = {0};
    if (argc != 2 || !read_profile(argv[1], &p)) return 2;
    struct monitor m = {.count = p.count};
    for (unsigned i = 0; i < p.count; ++i)
        m.slots[i].deadline = (i + 1) * UINT64_C(100000000);
    for (unsigned i = 0; i < p.length; ++i) {
        uint64_t t = p.ms[i] * UINT64_C(1000000);
        for (struct boundary b = next_boundary(&m); b.pending && b.time <= t;
             b = next_boundary(&m)) advance(&m, b.time);
        receive(&m, t, p.seq[i], t, true);
    }
    for (struct boundary b = next_boundary(&m); b.pending; b = next_boundary(&m))
        advance(&m, b.time);
    return fflush(stdout) == EOF;
}
