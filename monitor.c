#include "classifier.h"
#include "demo.h"
#include "profile.h"
#include <unistd.h>

int main(int argc, char **argv)
{
    struct profile profile = {0};
    if (argc != 2 || !read_profile(argv[1], &profile)) return 2;
    int chid = ChannelCreate(0);
    if (chid == -1) { perror("ChannelCreate"); return 1; }
    uint64_t start = now_ns() + 2000 * MS;
    struct monitor m = {.count = profile.count};
    for (size_t i = 0; i < m.count; ++i)
        m.slots[i].deadline = start + (i + 1) * 100 * MS;
    fprintf(stderr, "%ld %d %" PRIu64 "\n", (long)getpid(), chid, start);
    uint64_t finish = start + (profile.count * 100 + 100) * MS;
    for (;;) {
        struct boundary b = next_boundary(&m);
        if (!b.pending) {
            if (now_ns() >= finish) break;
            b.time = finish;
        }
        union { struct heartbeat msg; struct _pulse pulse; } buf = {0};
        struct _msg_info info;
        if (TimerTimeout(CLOCK_MONOTONIC, TIMER_ABSTIME | _NTO_TIMEOUT_RECEIVE,
                         NULL, &b.time, NULL) == -1) {
            perror("TimerTimeout"); return 1;
        }
        rcvid_t id = MsgReceive(chid, &buf, sizeof buf, &info);
        int err = errno;
        uint64_t seen = now_ns();
        if (id < 0 && err != ETIMEDOUT && err != EINTR) {
            errno = err; perror("MsgReceive"); return 1;
        }
        advance(&m, seen);
        if (id <= 0) continue;
        bool valid = info.msglen == sizeof buf.msg && info.srcmsglen == sizeof buf.msg;
        struct heartbeat msg = {0};
        if (valid) msg = buf.msg;
        valid = valid && msg.type == HEARTBEAT && msg.sent <= seen &&
                msg.seq >= 1 && msg.seq <= m.count;
        receive(&m, seen, msg.seq, msg.sent, valid);
        if (MsgReply(id, valid ? 0 : 1, NULL, 0) == -1 && errno != ESRCH) {
            perror("MsgReply"); return 1;
        }
    }
    return ChannelDestroy(chid) == -1 || fflush(stdout) == EOF;
}
