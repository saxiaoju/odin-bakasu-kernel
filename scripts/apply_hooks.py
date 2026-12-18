#!/usr/bin/env python3
"""
Inject BakaSU Manual Hook call sites into a 5.4 kernel tree.
Regex anchors with flexible whitespace. Idempotent. Fails loudly on missing anchor.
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
    """edits: list of (name, regex_pattern, insertion). Insert AFTER match end."""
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

    for name, pattern, insertion in edits:
        call = insertion.strip().splitlines()[0].strip()
        if call and call in src:
            print(f"  [skip] {path}: {name} already present")
            continue
        m = re.search(pattern, src)
        if not m:
            errors.append(f"ANCHOR NOT FOUND in {path}: {name} -> {pattern[:60]!r}")
            continue
        src = src[:m.end()] + insertion + src[m.end():]
        print(f"  [ ok] {path}: {name}")
    if src != orig:
        open(full, "w", encoding="utf-8", errors="surrogateescape").write(src)


# fs/open.c : faccessat
patch("fs/open.c",
    "#ifdef CONFIG_KSU_MANUAL_HOOK\n"
    "__attribute__((hot))\n"
    "extern int ksu_handle_faccessat(int *dfd, const char __user **filename_user, int *mode, int *flags);\n"
    "#endif\n",
    "ksu_handle_faccessat",
    [("faccessat hook",
      r"SYSCALL_DEFINE3\(faccessat,[^\n]*\)\s*\{",
      "\n#ifdef CONFIG_KSU_MANUAL_HOOK\n\tksu_handle_faccessat(&dfd, &filename, &mode, NULL);\n#endif")])

# fs/stat.c : newfstatat / fstatat64 / newfstat / fstat64
patch("fs/stat.c",
    "#ifdef CONFIG_KSU_MANUAL_HOOK\n"
    "__attribute__((hot))\n"
    "extern int ksu_handle_stat(int *dfd, const char __user **filename_user, int *flags);\n"
    "extern void ksu_handle_newfstat_ret(unsigned int *fd, struct stat __user **statbuf_ptr);\n"
    "extern void ksu_handle_fstat64_ret(unsigned long *fd, struct stat64 __user **statbuf_ptr);\n"
    "#endif\n",
    "ksu_handle_stat",
    [
      ("newfstatat hook",
       r"SYSCALL_DEFINE4\(newfstatat,[^\n]*\)\s*\{",
       "\n#ifdef CONFIG_KSU_MANUAL_HOOK\n\tksu_handle_stat(&dfd, &filename, &flag);\n#endif"),
      ("fstatat64 hook",
       r"SYSCALL_DEFINE4\(fstatat64,[^\n]*\)\s*\{",
       "\n#ifdef CONFIG_KSU_MANUAL_HOOK\n\tksu_handle_stat(&dfd, &filename, &flag);\n#endif"),
      ("newfstat ret hook",
       r"SYSCALL_DEFINE2\(newfstat,\s*unsigned int, fd, struct stat __user \*, statbuf\)\s*\{",
       "\n#ifdef CONFIG_KSU_MANUAL_HOOK\n\tksu_handle_newfstat_ret(&fd, &statbuf);\n#endif"),
      ("fstat64 ret hook",
       r"SYSCALL_DEFINE2\(fstat64,\s*unsigned long, fd, struct stat64 __user \*, statbuf\)\s*\{",
       "\n#ifdef CONFIG_KSU_MANUAL_HOOK\n\tksu_handle_fstat64_ret(&fd, &statbuf);\n#endif"),
    ])

# fs/exec.c : execveat + post at out_ret
patch("fs/exec.c",
    "#ifdef CONFIG_KSU_MANUAL_HOOK\n"
    "__attribute__((hot))\n"
    "extern int ksu_handle_execveat(int *fd, struct filename **filename_ptr, void *argv, void *envp, int *flags);\n"
    "__attribute__((hot))\n"
    "extern int ksu_handle_post_execveat(int *fd, struct filename **filename_ptr, void *argv, void *envp, int *flags, int *retval);\n"
    "#endif\n",
    "ksu_handle_execveat",
    [
      ("execveat hook",
       r"static int __do_execve_file\([^\n]*\)\s*\{",
       "\n#ifdef CONFIG_KSU_MANUAL_HOOK\n\tksu_handle_execveat(&fd, &filename, &argv, &envp, &flags);\n#endif"),
      ("post execveat hook",
       r"\n[ \t]*out_ret:",
       "\n#ifdef CONFIG_KSU_MANUAL_HOOK\n\tksu_handle_post_execveat(&fd, &filename, &argv, &envp, &flags, &retval);\n#endif"),
    ])

# kernel/reboot.c : sys_reboot
patch("kernel/reboot.c",
    "#ifdef CONFIG_KSU_MANUAL_HOOK\n"
    "extern int ksu_handle_sys_reboot(int magic1, int magic2, unsigned int cmd, void __user **arg);\n"
    "#endif\n",
    "ksu_handle_sys_reboot",
    [("sys_reboot hook",
      r"SYSCALL_DEFINE4\(reboot,[^\n]*\)\s*\{",
      "\n#ifdef CONFIG_KSU_MANUAL_HOOK\n\tksu_handle_sys_reboot(magic1, magic2, cmd, &arg);\n#endif")])

if errors:
    print("\n[FAIL] Hook injection failed:")
    for e in errors:
        print("  -", e)
    sys.exit(1)

print("\n[OK] All Manual Hook call sites injected (idempotent).")
