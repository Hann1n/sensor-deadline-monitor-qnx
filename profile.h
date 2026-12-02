#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#include <errno.h>

struct profile { unsigned count, length, ms[128], seq[128]; };

static int read_profile(const char *path, struct profile *p)
{
    FILE *f = fopen(path, "r");
    if (!f) { perror(path); return 0; }
    char line[96];
    unsigned row = 0;
    int ok = 1;
    while (ok && fgets(line, sizeof line, f)) {
        unsigned long value[2] = {0};
        char *s = line;
        unsigned fields = row ? 2 : 1;
        ok = strchr(line, '\n') != NULL;
        for (unsigned i = 0; ok && i < fields; ++i) {
            while (isspace((unsigned char)*s)) ++s;
            if (!isdigit((unsigned char)*s)) { ok = 0; break; }
            errno = 0;
            value[i] = strtoul(s, &s, 10);
            ok = !errno && isspace((unsigned char)*s);
        }
        while (isspace((unsigned char)*s)) ++s;
        if (!ok || *s) { ok = 0; break; }
        if (!row) {
            ok = value[0] >= 1 && value[0] <= 64;
            if (ok) p->count = (unsigned)value[0];
        } else {
            unsigned i = row - 1;
            ok = i < 128 && value[0] <= p->count * 100 + 50 &&
                 value[1] >= 1 && value[1] <= p->count &&
                 (!i || value[0] >= p->ms[i-1]);
            if (ok) {
                p->ms[i] = (unsigned)value[0];
                p->seq[i] = (unsigned)value[1];
                ++p->length;
            }
        }
        ++row;
    }
    ok = ok && row && !ferror(f);
    fclose(f);
    if (!ok) fprintf(stderr, "invalid profile %s\n", path);
    return ok;
}
