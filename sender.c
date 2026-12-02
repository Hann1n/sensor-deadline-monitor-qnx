#include "demo.h"
#include "profile.h"
#include <errno.h>
#include <limits.h>
#include <sys/netmgr.h>

static uint64_t number(const char *s, uint64_t max)
{
    char *end;
    errno = 0;
    uintmax_t n = strtoumax(s, &end, 10);
    if (*s < '0' || *s > '9' || *end || errno || n > max) exit(2);
    return n;
}

int main(int argc, char **argv)
{
    if (argc != 5) { fputs("sender PID CHID START_NS PROFILE\n", stderr); return 2; }
    struct profile profile = {0};
    if (!read_profile(argv[4], &profile)) return 2;
    int pid = (int)number(argv[1], INT_MAX);
    int chid = (int)number(argv[2], INT_MAX);
    uint64_t start = number(argv[3], UINT64_MAX - 6450 * MS);
    uint64_t now = now_ns();
    if (!pid || start < now || start - now > 3000 * MS) return 2;
    int coid = ConnectAttach(ND_LOCAL_NODE, pid, chid, _NTO_SIDE_CHANNEL, 0);
    if (coid == -1) { perror("ConnectAttach"); return 1; }
    for (unsigned i = 0; i < profile.length; ++i) {
        uint64_t t = start + profile.ms[i] * MS;
        struct timespec ts = {t / 1000000000, t % 1000000000};
        int err;
        do { err = clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &ts, NULL); }
        while (err == EINTR);
        if (err) { errno = err; perror("clock_nanosleep"); return 1; }
        struct heartbeat msg = {HEARTBEAT, profile.seq[i], now_ns()};
        uint64_t limit = 250 * MS;
        if (TimerTimeout(CLOCK_MONOTONIC, _NTO_TIMEOUT_SEND | _NTO_TIMEOUT_REPLY,
                         NULL, &limit, NULL) == -1) { perror("TimerTimeout"); return 1; }
        if (MsgSend(coid, &msg, sizeof msg, NULL, 0) != 0) {
            fputs("MsgSend failed or heartbeat rejected\n", stderr); return 1;
        }
    }
    return ConnectDetach(coid) == -1;
}
