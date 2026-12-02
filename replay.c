#include "classifier.h"

static bool fields(char *line, uint64_t *out, size_t capacity, size_t *count)
{
    *count = 0;
    if (!strchr(line, '\n'))
        return false;
    while (*line) {
        if (isspace((unsigned char)*line)) {
            ++line;
            continue;
        }
        if (*count == capacity || !isdigit((unsigned char)*line))
            return false;
        char *end;
        errno = 0;
        uintmax_t n = strtoumax(line, &end, 10);
        if (errno || n > UINT64_MAX || !isspace((unsigned char)*end))
            return false;
        out[(*count)++] = (uint64_t)n;
        line = end;
    }
    return true;
}

static void drive(struct monitor *m, uint64_t lag, const uint64_t *observation)
{
    for (struct boundary b = next_boundary(m); b.pending; b = next_boundary(m)) {
        uint64_t wake = b.time + lag;
        if (observation && *observation <= wake)
            break;
        advance(m, wake);
    }
    if (observation)
        advance(m, *observation);
}

int main(void)
{
    struct monitor m = {0};
    char line[2048];
    uint64_t lag, deadlines[MAX_SEQUENCES], packet[4], previous = 0;
    size_t count;
    if (!fgets(line, sizeof line, stdin) || !fields(line, &lag, 1, &count) ||
        count != 1 || lag > UINT64_MAX - GRACE_NS)
        goto invalid;
    if (!fgets(line, sizeof line, stdin) ||
        !fields(line, deadlines, MAX_SEQUENCES, &m.count) || m.count == 0)
        goto invalid;
    for (size_t i = 0; i < m.count; ++i) {
        if (deadlines[i] > UINT64_MAX - GRACE_NS - lag)
            goto invalid;
        m.slots[i].deadline = deadlines[i];
    }
    while (fgets(line, sizeof line, stdin)) {
        if (!fields(line, packet, 4, &count) || count != 4 ||
            packet[0] < previous || packet[2] > packet[0] || packet[3] > 1)
            goto invalid;
        drive(&m, lag, &packet[0]);
        receive(&m, packet[0], packet[1], packet[2], packet[3] == 1);
        previous = packet[0];
    }
    if (ferror(stdin))
        goto invalid;
    drive(&m, lag, NULL);
    return fflush(stdout) == EOF ? 1 : 0;

invalid:
    fputs("invalid fixture\n", stderr);
    return 2;
}
