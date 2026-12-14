// SPDX-License-Identifier: GPL-3.0-only
// panel-idle-guard: keep the TicWatch Pro 3 Ultra's ICNA3310 panel out of its idle mode in always-on.
//
// msm mdss switches the panel to idle mode (DCS 0x39) whenever the display enters a low-power (doze) state.
// This panel shows the same backlight value ~1.7-2x brighter in idle mode, so always-on jumps in brightness
// a moment after it starts and dims again on wake-up. This root helper waits for the low-power transition
// (the kernel's sysfs_notify on fb0's show_blank_event) and at once sends DCS 0x38 (idle mode off) through
// the mdss debugfs panel interface. The kernel still believes idle mode is on, so it sends nothing more until
// the next wake-up, where it sends 0x38 itself (no change for the panel).
//
// Whitelist: the only command it ever sends is 38 00 (DCS short write), and only when the display has just
// entered a low-power state from on or off. It logs each one to the kernel log.
//
// Wake lock: the launcher's switch to always-on is often the last thing before the system suspends, so the
// guard could be frozen between the kernel's idle-on and its own idle-off (seen: idle mode stayed for ~1 s,
// until the next wake-up). It therefore holds a wake lock while the display is on (mce keeps the system awake
// then anyway) and releases it right after sending idle-off. 1 h timeout as a safety net; released on SIGTERM.
//
//   panel-idle-guard        run (as root)
//   panel-idle-guard -n     dry run: log the transitions, send nothing
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define STATE_PATH "/sys/class/graphics/fb0/show_blank_event"
#define DBG_TYPE   "/sys/kernel/debug/mdp/panel_cmd_data_type"
#define DBG_REG    "/sys/kernel/debug/mdp/panel_reg"
#define WAKE_LOCK   "/sys/power/wake_lock"
#define WAKE_UNLOCK "/sys/power/wake_unlock"
#define LOCK_NAME   "panel-idle-guard"

static volatile sig_atomic_t stop;
static void on_signal(int sig) { (void)sig; stop = 1; }

static void klog(const char *fmt, ...)
{
    char buf[160];
    int n = snprintf(buf, sizeof(buf), "<6>panel-idle-guard: ");
    va_list ap;
    va_start(ap, fmt);
    n += vsnprintf(buf + n, sizeof(buf) - n, fmt, ap);
    va_end(ap);
    int fd = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
    if (fd >= 0) {
        if (write(fd, buf, n) < 0) { }
        close(fd);
    }
    fprintf(stderr, "%s\n", buf + 3);
}

// "panel_power_on = <state>": 0 off, 1 on, 2 low power 1 (doze), 3 low power 2 (doze suspend)
static int read_state(int fd)
{
    char buf[64] = {0};
    if (lseek(fd, 0, SEEK_SET) < 0)
        return -1;
    ssize_t n = read(fd, buf, sizeof(buf) - 1);
    if (n <= 0)
        return -1;
    const char *eq = strchr(buf, '=');
    return eq ? atoi(eq + 1) : -1;
}

static int write_str(const char *path, const char *s)
{
    int fd = open(path, O_WRONLY | O_CLOEXEC);
    if (fd < 0)
        return -errno;
    ssize_t n = write(fd, s, strlen(s));
    int err = n < 0 ? -errno : 0;
    close(fd);
    return err;
}

static int idle_off(void)
{
    // DCS short write with one parameter (0x15), the packet type the kernel uses for its own page select;
    // the debugfs writer needs at least two bytes. Then back to the debugfs default (0x39, long write).
    int err = write_str(DBG_TYPE, "0x15");
    if (err)
        return err;
    err = write_str(DBG_REG, "38 00");
    write_str(DBG_TYPE, "0x39");
    return err;
}

static int is_lp(int s) { return s == 2 || s == 3; }

static void hold_awake(int on)
{
    if (on)
        write_str(WAKE_LOCK, LOCK_NAME " 3600000000000");   // timeout in ns: 1 h
    else
        write_str(WAKE_UNLOCK, LOCK_NAME);                  // EINVAL if not held: fine
}

int main(int argc, char **argv)
{
    int dry = argc > 1 && strcmp(argv[1], "-n") == 0;
    int fd = open(STATE_PATH, O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        perror(STATE_PATH);
        return 1;
    }
    struct sigaction sa = { .sa_handler = on_signal };
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);

    int prev = read_state(fd);
    hold_awake(prev == 1);
    klog("started%s, display state %d", dry ? " (dry run)" : "", prev);
    while (!stop) {
        struct pollfd p = { .fd = fd, .events = POLLPRI | POLLERR };
        if (poll(&p, 1, -1) < 0) {
            if (errno == EINTR)
                continue;
            perror("poll");
            break;
        }
        int s = read_state(fd);
        if (is_lp(s) && !is_lp(prev)) {
            int err = dry ? 0 : idle_off();
            klog("state %d -> %d: %s%s", prev, s, dry ? "would send idle off" : "idle off sent",
                 err ? strerror(-err) : "");
        }
        if (s == 1 && prev != 1)
            hold_awake(1);
        else if (s != 1 && prev == 1)
            hold_awake(0);
        prev = s;
    }
    hold_awake(0);
    klog("stopped");
    return 0;
}
