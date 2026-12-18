#!/usr/bin/env python3
"""
Patch init_uts_ns.release in a raw arm64 kernel Image so that `uname -r` reports
a custom string, WITHOUT touching the vermagic string.

WHY
---
On Xiaomi MIX 4 (odin) the 102 vendor modules in /vendor/lib/modules were
compiled against release "5.4.302-qgki-odin-QiuChenly" with CONFIG_MODVERSIONS=y.
Their vermagic string AND their modversion symbol CRCs only match a kernel built
with that exact release string.

CONFIG_MODULE_FORCE_LOAD=y bypasses the vermagic *string* comparison, but it can
NOT bypass the modversion CRC check. So CONFIG_LOCALVERSION must stay at the
source tree's value ("-qgki-odin-QiuChenly") at build time.

The upstream author instead patched the finished binary: he rewrote only
init_uts_ns.release (what uname reads) and left the vermagic copy alone. We do
the same, so the display/touch/audio/camera modules keep loading.

HOW THE TARGET IS LOCATED
-------------------------
In 5.4, struct uts_namespace embeds fixed-size char arrays (release, version,
sysname, ...), so in .data the release string sits immediately next to the
version string ("UTS_VERSION", e.g. "#1 SMP PREEMPT Fri Sep 18 02:05:41 CST 2026").
We find the UTS_VERSION string and walk backwards over NUL padding to the end of
the preceding string - that is init_uts_ns.release.

Verified against the factory boot_a.img: located at offset 38359862.

NOTE: the regexes below are built from character codes instead of literal
escape sequences, so this file survives editors and paste operations that
mangle backslashes.
"""
import sys, re, argparse

_S = chr(92)  # backslash

UTS_LEN = 64
_NUMVER = "^" + _S + "d+" + _S + "." + _S + "d+" + _S + "." + _S + "d+"
_VERB = rb"#[0-9]+ SMP [A-Z]{3,10} [A-Z][a-z]{2} [A-Z][a-z]{2} [ 0-9][0-9] [0-9]{2}:[0-9]{2}:[0-9]{2}"

def find_release_slot(data, verbose=False):
    """Locate init_uts_ns.release. Returns (offset, length, bytes) or None."""
    cands = []
    for vm in re.finditer(_VERB, data):
        vpos = vm.start()
        p = vpos - 1
        while p >= 0 and data[p] == 0:
            p -= 1
        if p < 0:
            continue
        end = p + 1
        start = end
        while start > 0 and data[start - 1] != 0:
            start -= 1
        s = data[start:end]
        if not s or len(s) > UTS_LEN:
            continue
        if not re.match(_NUMVER.encode(), s):
            continue
        cands.append((start, len(s), s))
    if not cands:
        return None
    if len(cands) > 1 and verbose:
        print("  candidates:", [(c[0], c[2]) for c in cands])
    return cands[0]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("image")
    ap.add_argument("--new", required=True,
                    help='new release string, e.g. "5.4.302-qgki-odin-Taotao"')
    ap.add_argument("--expect-vermagic", default=None,
                    help="vermagic copy that must remain intact")
    ap.add_argument("--out", default=None)
    args = ap.parse_args()

    data = bytearray(open(args.image, "rb").read())
    new = args.new.encode()

    if len(new) >= UTS_LEN:
        print("[!] new release too long: %d bytes, UTS_LEN is %d" % (len(new), UTS_LEN))
        sys.exit(1)
    if not re.match(_NUMVER.encode(), new):
        print("[!] new release must look like <major>.<minor>.<patch>[-suffix]")
        sys.exit(1)

    hit = find_release_slot(data, verbose=True)
    if not hit:
        print("[!] could not locate init_uts_ns.release (no UTS_VERSION neighbour)")
        sys.exit(1)

    off, ln, old = hit
    print("[+] init_uts_ns.release at offset %d (len %d): %r" % (off, ln, bytes(old)))
    print("    uname before: %s" % old.decode("latin1"))
    print("    uname after : %s" % new.decode("latin1"))

    if args.expect_vermagic:
        cnt = data.count(args.expect_vermagic.encode())
        print("    vermagic copy of %r still present: %d occurrence(s)"
              % (args.expect_vermagic, cnt))
        if cnt == 0:
            print("[!] expected vermagic string not found - aborting")
            sys.exit(1)

    data[off:off + ln] = b"\x00" * ln
    data[off:off + len(new)] = new

    out = args.out or args.image
    open(out, "wb").write(bytes(data))
    print("[OK] patched -> %s" % out)
    print("    NOTE: the vermagic string was NOT touched, vendor modules still match.")


if __name__ == "__main__":
    main()
