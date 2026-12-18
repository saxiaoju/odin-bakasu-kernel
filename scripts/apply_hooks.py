#!/usr/bin/env python3
"""
Inject BakaSU Manual Hook call sites into a 5.4 kernel tree (Xiaomi MIX 4 / odin).

REQUIREMENTS enforced by BakaSU kernel/tools/manual_hook_check.mk (compiled against
the SOURCE TREE with plain `grep -F`, so every required string must really appear
in the right file):

  fs/exec.c      : ksu_handle_execveat
  fs/open.c      : ksu_handle_faccessat
  fs/stat.c      : ksu_handle_stat
  fs/stat.c      : ksu_handle_newfstat_ret
  fs/stat.c      : ksu_handle_fstat64_ret
  kernel/reboot.c: ksu_handle_sys_reboot

ABI (verified against BakaSU sources + odin 5.4 sources):
  int  ksu_handle_execveat(int *fd, struct filename **filename_ptr, void *argv, void *envp, int *flags)
  int  ksu_handle_post_execveat(int *fd, struct filename **filename_ptr, void *argv, void *envp, int *flags, int *retval)
  int  ksu_handle_faccessat(int *dfd, const char __user **filename_user, int *mode, int *flags)
  int  ksu_handle_stat(int *dfd, const char __user **filename_user, int *flags)
  void ksu_handle_newfstat_ret(unsigned int *fd, struct stat __user **statbuf_ptr)
  void ksu_handle_fstat64_ret(unsigned long *fd, struct stat64 __user **statbuf_ptr)
  int  ksu_handle_sys_reboot(int magic1, int magic2, unsigned int cmd, void __user **arg)

  IMPORTANT: in odin 5.4 __do_execve_file(), argv/envp are `struct user_arg_ptr`
  passed BY VALUE. They must be forwarded as `argv, envp` (NOT `&argv, &envp`).

Idempotency: each edit carries its own unique CALL marker; the #ifdef guard token
is NOT usable as a marker because the extern block also contains it.
"""
import sys, os, re

KDIR = sys.argv[1] if len(sys.argv) > 1 else "kernel"
errors = []


def add_externs(src, block, guard_token):
    if guard_token in src:
        return src
    m = re.search(r"^#include\s+[<\"].*[>\"]", src, re.M)
    if not m:
        raise RuntimeError("no #include line found")
    return src[:m.start()] + block + "\n" + src[m.start():]


def patch(path, externs, guard_token, edits):
    """edits: list of (name, regex_pattern, insertion, call_marker)."""
    full = os.path.join(KDIR, path)
    if not os.path.isfile(full):
        errors.append(f"MISSING FILE: {full}")
        return
    src = open(full, encoding="utf-8", errors="surrogateescape").read()
    orig = src
    try:
        src = add_externs(src, externs, guard_token)
        print(f"  [ ok] {path}: extern declarations")
    except Exception as e:
        errors.append(f"{path}: extern insertion failed: {e}")

    for name, pattern, insertion, marker in edits:
        if marker in src:
            print(f"  [skip] {path}: {name} already present")
            continue
        m = re.search(pattern, src)
        if not m:
            errors.append(f"ANCHOR NOT FOUND in {path}: {name} -> {pattern[:70]!r}")
            continue
        src = src[:m.end()] + insertion + src[m.end():]
        print(f"  [ ok] {path}: {name}")
    if src != orig:
        open(full, "w", encoding="utf-8", errors="surrogateescape").write(src)


# ------------------------------------------------------------------ fs/open.c
# SYSCALL_DEFINE3(faccessat, int, dfd, const char __user *, filename, int, mode)
patch("fs/open.c",
    "#ifdef CONFIG_KSU_MANUAL_HOOK\n"
    "extern int ksu_handle_faccessat(int *dfd, const char __user **filename_user, int *mode, int *flags);\n"
    "#endif\n",
    "ksu_handle_faccessat",
    [("faccessat hook",
      r"SYSCALL_DEFINE3\(faccessat,[\s\S]*?\)\s*\{",
      "\n#ifdef CONFIG_KSU_MANUAL_HOOK\n\tksu_handle_faccessat(&dfd, &filename, &mode, NULL);\n#endif",
      "ksu_handle_faccessat(&dfd, &filename, &mode, NULL);")])

# ------------------------------------------------------------------ fs/stat.c
# newfstatat(int dfd, const char __user *filename, struct stat __user *statbuf, int flag)
# fstatat64(int dfd, const char __user *filename, struct stat64 __user *statbuf, int flag)
# newfstat(unsigned int fd, struct stat __user *statbuf)
# fstat64(unsigned long fd, struct stat64 __user *statbuf)
#
# NOTE: BakaSU exports ksu_handle_newfstat_ret() / ksu_handle_fstat64_ret() but
# never calls them itself - they MUST be called from the kernel side. The statbuf
# pointer is only valid after the copy succeeded, so hook the return path.
patch("fs/stat.c",
    "#ifdef CONFIG_KSU_MANUAL_HOOK\n"
    "extern int ksu_handle_stat(int *dfd, const char __user **filename_user, int *flags);\n"
    "extern void ksu_handle_newfstat_ret(unsigned int *fd, struct stat __user **statbuf_ptr);\n"
    "extern void ksu_handle_fstat64_ret(unsigned long *fd, struct stat64 __user **statbuf_ptr);\n"
    "#endif\n",
    "ksu_handle_stat",
    [
      ("newfstatat hook",
       r"SYSCALL_DEFINE4\(newfstatat,[\s\S]*?\)\s*\{",
       "\n#ifdef CONFIG_KSU_MANUAL_HOOK\n\tksu_handle_stat(&dfd, &filename, &flag);\n#endif",
       "ksu_handle_stat(&dfd, &filename, &flag);"),
      ("fstatat64 hook",
       r"SYSCALL_DEFINE4\(fstatat64,[\s\S]*?\)\s*\{",
       "\n#ifdef CONFIG_KSU_MANUAL_HOOK\n\tksu_handle_stat(&dfd, &filename, &flag);\n#endif",
       "ksu_handle_stat(&dfd, &filename, &flag); /* fstatat64 */"),
      ("newfstat ret hook",
       r"(SYSCALL_DEFINE2\(newfstat,[\s\S]*?\)\s*\{[\s\S]*?return error;)",
       "\n#ifdef CONFIG_KSU_MANUAL_HOOK\n\tksu_handle_newfstat_ret(&fd, &statbuf);\n#endif",
       "ksu_handle_newfstat_ret(&fd, &statbuf);"),
      ("fstat64 ret hook",
       r"(SYSCALL_DEFINE2\(fstat64,[\s\S]*?\)\s*\{[\s\S]*?return error;)",
       "\n#ifdef CONFIG_KSU_MANUAL_HOOK\n\tksu_handle_fstat64_ret(&fd, &statbuf);\n#endif",
       "ksu_handle_fstat64_ret(&fd, &statbuf);"),
    ])

# ------------------------------------------------------------------ fs/exec.c
# static int __do_execve_file(int fd, struct filename *filename,
#                             struct user_arg_ptr argv, struct user_arg_ptr envp,
#                             int flags, struct file *file)
# argv/envp are BY VALUE in 5.4 -> forward as `argv, envp`.
patch("fs/exec.c",
    "#ifdef CONFIG_KSU_MANUAL_HOOK\n"
    "extern int ksu_handle_execveat(int *fd, struct filename **filename_ptr, void *argv, void *envp, int *flags);\n"
    "extern int ksu_handle_post_execveat(int *fd, struct filename **filename_ptr, void *argv, void *envp, int *flags, int *retval);\n"
    "#endif\n",
    "ksu_handle_execveat",
    [
      ("execveat hook",
       r"static int __do_execve_file\([\s\S]*?\)\s*\{",
       "\n#ifdef CONFIG_KSU_MANUAL_HOOK\n\tksu_handle_execveat(&fd, &filename, argv, envp, &flags);\n#endif",
       "ksu_handle_execveat(&fd, &filename, argv, envp, &flags);"),
      ("post execveat hook",
       r"\n[ \t]*out_ret:",
       "\n#ifdef CONFIG_KSU_MANUAL_HOOK\n\tksu_handle_post_execveat(&fd, &filename, argv, envp, &flags, &retval);\n#endif",
       "ksu_handle_post_execveat(&fd, &filename, argv, envp, &flags, &retval);"),
    ])

# --------------------------------------------------------------- kernel/reboot.c
# SYSCALL_DEFINE4(reboot, int, magic1, int, magic2, unsigned int, cmd, void __user *, arg)
patch("kernel/reboot.c",
    "#ifdef CONFIG_KSU_MANUAL_HOOK\n"
    "extern int ksu_handle_sys_reboot(int magic1, int magic2, unsigned int cmd, void __user **arg);\n"
    "#endif\n",
    "ksu_handle_sys_reboot",
    [("sys_reboot hook",
      r"SYSCALL_DEFINE4\(reboot,[\s\S]*?\)\s*\{",
      "\n#ifdef CONFIG_KSU_MANUAL_HOOK\n\tksu_handle_sys_reboot(magic1, magic2, cmd, &arg);\n#endif",
      "ksu_handle_sys_reboot(magic1, magic2, cmd, &arg);")])

if errors:
    print("\n[FAIL] Hook injection failed:")
    for e in errors:
        print("  -", e)
    sys.exit(1)

print("\n[OK] All Manual Hook call sites injected (idempotent).")
#CLEARED_CHECK
