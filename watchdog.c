#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static volatile sig_atomic_t interrupted;

static void cancel(int sig)
{
    interrupted = sig;
}

/* Descendants inherit the child's process group, including background pipelines. */
int main(int argc, char **argv)
{
    if (argc < 3) return 2;
    char *end;
    long seconds = strtol(argv[1], &end, 10);
    if (*end || seconds < 1 || seconds > 300) return 2;
    struct sigaction action = {.sa_handler = cancel};
    if (sigemptyset(&action.sa_mask) || sigaction(SIGHUP, &action, NULL) ||
        sigaction(SIGINT, &action, NULL) || sigaction(SIGTERM, &action, NULL)) return 1;
    struct timespec start, now;
    if (clock_gettime(CLOCK_MONOTONIC, &start)) return 1;
    pid_t child = fork();
    if (child < 0) return 1;
    if (!child) {
        if (setpgid(0, 0)) _exit(126);
        execvp(argv[2], argv + 2);
        _exit(127);
    }
    if (setpgid(child, child) && errno != EACCES && errno != ESRCH) {
        kill(child, SIGKILL);
        while (waitpid(child, NULL, 0) < 0 && errno == EINTR) {}
        return 1;
    }
    int result = 1, status;
    for (;;) {
        if (interrupted) {
            result = 128 + interrupted;
            break;
        }
        pid_t done = waitpid(child, &status, WNOHANG);
        if (done == child) {
            result = WIFEXITED(status) ? WEXITSTATUS(status) : 1;
            break;
        }
        if ((done < 0 && errno != EINTR) || clock_gettime(CLOCK_MONOTONIC, &now)) break;
        if (now.tv_sec > start.tv_sec + seconds ||
            (now.tv_sec == start.tv_sec + seconds && now.tv_nsec >= start.tv_nsec)) {
            result = 124;
            break;
        }
        nanosleep(&(struct timespec){0, 20000000}, NULL);
    }
    if (result) {
        kill(-child, SIGKILL);
        while (waitpid(child, NULL, 0) < 0 && errno == EINTR) {}
    }
    return result;
}
