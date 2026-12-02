/* Shared receiver state and classification rules. */
#include <ctype.h>
#include <errno.h>
#include <inttypes.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MAX_SEQUENCES 64U
#define GRACE_NS UINT64_C(50000000)

enum phase { WAITING, MISSED, ACCEPTED, MISSING };
struct slot { uint64_t deadline; enum phase phase; };
struct monitor {
    struct slot slots[MAX_SEQUENCES];
    size_t count;
    bool degraded;
    unsigned good;
};
struct boundary { uint64_t time; size_t slot; bool pending; };

static struct boundary next_boundary(const struct monitor *m)
{
    struct boundary next = {0};
    for (size_t i = 0; i < m->count; ++i) {
        const struct slot *slot = &m->slots[i];
        if (slot->phase == ACCEPTED || slot->phase == MISSING)
            continue;
        uint64_t time = slot->deadline;
        if (slot->phase == MISSED)
            time += GRACE_NS;
        if (!next.pending || time < next.time)
            next = (struct boundary){time, i, true};
    }
    return next;
}

static void emit(const struct monitor *m, uint64_t now, uint64_t seq,
                 const char *kind, const uint64_t *sender)
{
    printf("%" PRIu64 ",%" PRIu64 ",%s,%s,", now, seq, kind,
           m->degraded ? "degraded" : "healthy");
    if (sender)
        printf("%" PRIu64, *sender);
    putchar('\n');
    if (fflush(stdout) == EOF) {
        perror("event output");
        exit(1);
    }
}

static void advance(struct monitor *m, uint64_t now)
{
    for (struct boundary b = next_boundary(m); b.pending && b.time <= now;
         b = next_boundary(m)) {
        struct slot *slot = &m->slots[b.slot];
        if (slot->phase == WAITING) {
            slot->phase = MISSED;
            m->degraded = true;
            m->good = 0;
            emit(m, now, b.slot + 1, "deadline_missed", NULL);
        } else {
            slot->phase = MISSING;
            emit(m, now, b.slot + 1, "missing", NULL);
        }
    }
}

static void receive(struct monitor *m, uint64_t now, uint64_t seq,
                    uint64_t send, bool valid)
{
    const char *kind = "malformed";
    if (valid && seq > 0 && seq <= m->count) {
        struct slot *slot = &m->slots[seq - 1];
        switch (slot->phase) {
        case ACCEPTED: kind = "duplicate"; break;
        case MISSING: kind = "stale"; break;
        case MISSED:
            kind = "late";
            slot->phase = ACCEPTED;
            break;
        case WAITING:
            kind = "on_time";
            slot->phase = ACCEPTED;
            if (m->degraded)
                ++m->good;
            break;
        }
    }
    emit(m, now, seq, kind, &send);
    if (m->degraded && m->good == 3) {
        m->degraded = false;
        emit(m, now, seq, "recovered", &send);
    }
}

