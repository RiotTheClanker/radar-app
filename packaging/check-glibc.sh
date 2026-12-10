#!/usr/bin/env bash
# Fail if anything in the Linux bundle needs a newer glibc than we promise.
#   ./packaging/check-glibc.sh <bundle dir> [max version, default 2.35]
# The .deb is built on a GitHub runner, and a binary linked there needs that
# runner's glibc or newer. When ubuntu-latest moved to 26.04 (glibc 2.43) the
# Rust engine started needing 2.43, and the app silently failed to start on
# every older distro. This check stops that from shipping again.
set -euo pipefail
DIR="${1:?usage: check-glibc.sh <bundle dir> [max version]}"
MAX="${2:-2.35}"
bad=0
while IFS= read -r f; do
  file -b "$f" | grep -q '^ELF' || continue
  need=$(objdump -T "$f" 2>/dev/null | grep -o 'GLIBC_[0-9][0-9.]*' \
    | sed 's/GLIBC_//' | sort -uV | tail -1 || true)
  [ -z "$need" ] && continue
  if [ "$(printf '%s\n%s\n' "$need" "$MAX" | sort -V | tail -1)" != "$MAX" ]; then
    echo "$f needs glibc $need, newer than $MAX" >&2
    bad=1
  else
    echo "$f: glibc $need"
  fi
done < <(find "$DIR" -type f)
exit $bad
