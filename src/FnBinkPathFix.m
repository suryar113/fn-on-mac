// FnBinkPathFix.dylib — repairs raw-posix file opens of UE-style relative
// paths ("../../../FortniteGame/...") inside the macOS Catalyst build.
//
// Why: the engine's own file layer translates ../../../FortniteGame/... to
// the container Documents directory (proven by the log writer), but Bink's
// low-level open path bypasses that layer and opens the path raw, relative
// to the process cwd (the container Data dir) — landing at
// ~/Library/FortniteGame/... which does not exist. Every BrightCalm loading
// movie therefore fails with "Error opening file" and the screen stays
// black over a live match.
//
// What this does: interposes open/openat/fopen. The original call always
// runs first. Only if it fails AND the path starts with
// "../../../FortniteGame/" do we retry with the prefix rewritten to the
// in-container Documents/FortniteGame/ absolute path — strictly additive,
// zero risk to opens that already work. Every rewrite attempt is appended
// to Documents/fnbink-diag.txt for verification.
//
// IMPORTANT implementation detail: all "real" file operations inside the
// fixups go through raw syscall(SYS_openat, ...) rather than the libc
// open/openat/fopen symbols. Interposed symbols re-enter the interposers
// (both ours and FnMacTweak's, which also hooks fopen) causing infinite
// recursion — proven in crash reports. fdopen is safe because nothing
// interposes it and it performs no path lookup itself.

#import <Foundation/Foundation.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>
#include <dirent.h>
#include <errno.h>

#define UE_PREFIX "../../../FortniteGame/"
#define UE_PREFIX_LEN 22

// e.g. /Users/surya/Library/Containers/<UUID>/Data/Documents/FortniteGame/
static char g_gameBase[1024] = {0};
static char g_diagPath[1200] = {0};

// raw openat that cannot re-enter any interposer
static int sys_openat_raw(int dirfd, const char *path, int flags, mode_t mode) {
    return syscall(SYS_openat, dirfd, path, flags, mode);
}

static void diagf(const char *fmt, ...) {
    if (!g_diagPath[0]) return;
    int fd = sys_openat_raw(AT_FDCWD, g_diagPath, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd < 0) return;
    char buf[1600];
    va_list ap; va_start(ap, fmt);
    int n = vsnprintf(buf, sizeof(buf) - 1, fmt, ap);
    va_end(ap);
    if (n > 0) {
        write(fd, buf, n);
        write(fd, "\n", 1);
    }
    close(fd);
}

// case-insensitive substring search
static const char *ci_strstr(const char *hay, const char *needle) {
    if (!hay || !needle || !*needle) return NULL;
    size_t nl = strlen(needle);
    for (const char *p = hay; *p; p++) {
        size_t i = 0;
        while (i < nl && p[i] && (p[i] == needle[i] || (p[i] >= 'A' && p[i] <= 'Z' ? p[i] + 32 : p[i]) == (needle[i] >= 'A' && needle[i] <= 'Z' ? needle[i] + 32 : needle[i]))) i++;
        if (i == nl) return p;
    }
    return NULL;
}

static int emit_rewrite(const char *suffix, size_t suffixlen, char *outbuf, size_t outsz) {
    size_t base = strlen(g_gameBase);
    if (base + suffixlen + 1 > outsz) return 0;
    memcpy(outbuf, g_gameBase, base);
    memcpy(outbuf + base, suffix, suffixlen);
    outbuf[base + suffixlen] = 0;
    return 1;
}

// returns 1 and fills outbuf if `path` is a UE-style path we can rewrite
static int rewrite_ue_path(const char *path, char *outbuf, size_t outsz) {
    if (!path || !g_gameBase[0]) return 0;
    // form 1: literal UE-relative prefix
    if (strncmp(path, UE_PREFIX, UE_PREFIX_LEN) == 0) {
        return emit_rewrite(path + UE_PREFIX_LEN, strlen(path + UE_PREFIX_LEN), outbuf, outsz);
    }
    // form 2: absolute path inside bundle cookeddata — suffix after fortnitegame/ maps to container
    const char *mark = ci_strstr(path, "cookeddata/fortnitegame/");
    if (mark) {
        const char *suffix = mark + strlen("cookeddata/fortnitegame/");
        return emit_rewrite(suffix, strlen(suffix), outbuf, outsz);
    }
    // form 3: absolute cookeddata path without the fortnitegame component (engine content)
    return 0;
}

// Optionally compile in the exact container path for this install:
//   -DFN_HARDCODED_GAME_BASE="\"/path/to/Data/Documents/FortniteGame/\""
// The sandboxed process cannot enumerate ~/Library/Containers, so the
// post-install step rebuilds with the real path once the container exists.
#ifndef FN_HARDCODED_GAME_BASE
#define FN_HARDCODED_GAME_BASE ""
#endif
#define HARDCODED_GAME_BASE FN_HARDCODED_GAME_BASE

__attribute__((constructor)) static void binkfix_init() {
    struct stat hst;
    if (HARDCODED_GAME_BASE[0] && stat(HARDCODED_GAME_BASE, &hst) == 0 && (hst.st_mode & S_IFDIR)) {
        snprintf(g_gameBase, sizeof(g_gameBase), "%s", HARDCODED_GAME_BASE);
    }
    const char *home = getenv("HOME");
    if (!home) home = "/Users/surya";
    char croot[1024];
    snprintf(croot, sizeof(croot), "%s/Library/Containers", home);
    DIR *d = g_gameBase[0] ? NULL : opendir(croot);
    if (d) {
        struct dirent *de;
        char probe[1400];
        struct stat st;
        while ((de = readdir(d))) {
            if (de->d_name[0] == '.') continue;
            snprintf(probe, sizeof(probe), "%s/%s/Data/Documents/FortniteGame", croot, de->d_name);
            if (stat(probe, &st) == 0 && (st.st_mode & S_IFDIR)) {
                snprintf(g_gameBase, sizeof(g_gameBase), "%s/", probe);
                break;
            }
        }
        closedir(d);
    }
    if (g_gameBase[0]) {
        // diag lives one level up from FortniteGame/ in Documents
        snprintf(g_diagPath, sizeof(g_diagPath), "%s../fnbink-diag.txt", g_gameBase);
        diagf("[BinkPathFix] init base=%s", g_gameBase);
    }
}

// --- interposed implementations -------------------------------------------

static int fix_open(const char *path, int flags, ...) {
    mode_t mode = 0;
    va_list ap; va_start(ap, flags);
    if (flags & O_CREAT) mode = (mode_t)va_arg(ap, int);
    va_end(ap);

    int fd = sys_openat_raw(AT_FDCWD, path, flags, mode);
    if (fd < 0 && path) {
        char rw[1400];
        if (rewrite_ue_path(path, rw, sizeof(rw))) {
            int fd2 = sys_openat_raw(AT_FDCWD, rw, flags, mode);
            diagf("[BinkPathFix] open('%s') failed -> rewrite '%s' -> %s",
                  path, rw, fd2 >= 0 ? "OK" : "FAIL");
            if (fd2 >= 0) return fd2;
        } else if (ci_strstr(path, ".bk2") || ci_strstr(path, "brightcalm")) {
            diagf("[BinkPathFix] open('%s') failed (no rewrite rule matched)", path);
        }
    }
    return fd;
}

static int fix_openat(int dirfd, const char *path, int flags, ...) {
    mode_t mode = 0;
    va_list ap; va_start(ap, flags);
    if (flags & O_CREAT) mode = (mode_t)va_arg(ap, int);
    va_end(ap);

    int fd = sys_openat_raw(dirfd, path, flags, mode);
    if (fd < 0) {
        char rw[1400];
        if (rewrite_ue_path(path, rw, sizeof(rw))) {
            int fd2 = sys_openat_raw(AT_FDCWD, rw, flags, mode);
            diagf("[BinkPathFix] openat('%s') failed -> rewrite '%s' -> %s",
                  path, rw, fd2 >= 0 ? "OK" : "FAIL");
            if (fd2 >= 0) return fd2;
        }
    }
    return fd;
}

static int mode_to_flags(const char *mode) {
    if (!mode || !mode[0]) return O_RDONLY;
    switch (mode[0]) {
        case 'r': return (mode[1] == '+') ? O_RDWR : O_RDONLY;
        case 'w': return (mode[1] == '+') ? (O_RDWR | O_CREAT | O_TRUNC) : (O_WRONLY | O_CREAT | O_TRUNC);
        case 'a': return (mode[1] == '+') ? (O_RDWR | O_CREAT | O_APPEND) : (O_WRONLY | O_CREAT | O_APPEND);
    }
    return O_RDONLY;
}

static FILE *fix_fopen(const char *path, const char *mode) {
    int flags = mode_to_flags(mode);
    int fd = sys_openat_raw(AT_FDCWD, path, flags, 0666);
    if (fd < 0) {
        char rw[1400];
        if (rewrite_ue_path(path, rw, sizeof(rw))) {
            int fd2 = sys_openat_raw(AT_FDCWD, rw, flags, 0666);
            diagf("[BinkPathFix] fopen('%s') failed -> rewrite '%s' -> %s",
                  path, rw, fd2 >= 0 ? "OK" : "FAIL");
            if (fd2 >= 0) fd = fd2;
        }
    }
    if (fd < 0) {
        errno = ENOENT;
        return NULL;
    }
    FILE *f = fdopen(fd, mode);
    if (!f) close(fd);
    return f;
}

// DYLD_INTERPOSE requires a flat namespace-independent dyld feature —
// available to all dynamically linked images on macOS.
#define DYLD_INTERPOSE(_replacement, _replacee) \
    __attribute__((used)) static struct { const void *replacement; const void *replacee; } \
    _interpose_##_replacee __attribute__((section("__DATA,__interpose"))) = { \
        (const void *)(unsigned long)&_replacement, (const void *)(unsigned long)&_replacee };

DYLD_INTERPOSE(fix_open, open)
DYLD_INTERPOSE(fix_openat, openat)
DYLD_INTERPOSE(fix_fopen, fopen)
