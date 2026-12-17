#!/usr/bin/env bash
# Fail if anything in the Linux bundle needs a newer glibc, or a newer x86-64
# CPU level, than we promise.
#   ./packaging/check-linux-bundle.sh <bundle dir> [max glibc, default 2.35]
# The .deb is built on a GitHub runner, and what is linked there can inherit
# the runner's glibc and CPU level. When ubuntu-latest moved to 26.04, the
# Rust engine started needing glibc 2.43 and radar_app was marked as needing
# x86-64-v3 (AVX2), so the app would not start on older distros or on CPUs
# from before about 2013 ("CPU ISA level is lower than required"). This check
# stops either from shipping again. x86-64-v2 is the highest level allowed.
set -euo pipefail
DIR="${1:?usage: check-linux-bundle.sh <bundle dir> [max glibc]}"
MAX="${2:-2.35}"
bad=0
while IFS= read -r f; do
  file -b "$f" | grep -q '^ELF' || continue
  need=$(objdump -T "$f" 2>/dev/null | grep -o 'GLIBC_[0-9][0-9.]*' \
    | sed 's/GLIBC_//' | sort -uV | tail -1 || true)
  if [ -n "$need" ] &&
     [ "$(printf '%s\n%s\n' "$need" "$MAX" | sort -V | tail -1)" != "$MAX" ]; then
    echo "$f needs glibc $need, newer than $MAX" >&2
    bad=1
  fi
  isa=$(readelf -n "$f" 2>/dev/null | grep -i 'x86 ISA needed' || true)
  if echo "$isa" | grep -Eq 'x86-64-v[34]'; then
    echo "$f needs a newer CPU than x86-64-v2:$isa" >&2
    bad=1
  fi
  echo "$f: glibc ${need:-none}${isa:+;$isa}"
done < <(find "$DIR" -type f)
exit $bad
