#!/bin/bash
# Compare the device libraries and headers of two toolchains. Debug sections
# are removed first, they hold build directory paths. Members and headers listed
# in ci/device-changes.txt are changed on purpose, and must differ; a member
# of "*" covers every member of that archive.
# Usage: compare-device.sh <reference toolchain dir> <toolchain dir>
set -uo pipefail
export LC_ALL=C

reference=$(cd "${1:?reference dir required}" && pwd)
built=$(cd "${2:?toolchain dir required}" && pwd)
bin=$built/bin/xtensa-lx106-elf
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0
expected=$(grep -v '^#' "$(dirname "$0")/device-changes.txt" | sed '/^$/d')
seen=$work/seen.txt
: >"$seen"

is_expected() { # <archive or header dir> <member or file>
  if echo "$expected" | grep -qxF "$1 $2"; then
    echo "$1 $2" >>"$seen"
  elif echo "$expected" | grep -qxF "$1 *"; then
    echo "$1 *" >>"$seen"
  else
    return 1
  fi
}

sha256() {
  if command -v sha256sum >/dev/null; then
    sha256sum | cut -d' ' -f1
  else
    shasum -a 256 | cut -d' ' -f1
  fi
}

hash_members() { # <archive> <dir>
  mkdir -p "$2" && cd "$2" || exit 1
  "$bin-ar" x "$1"
  for o in *; do
    "$bin-objcopy" --strip-debug "$o" "$o.stripped"
    echo "$(sha256 <"$o.stripped")  $o"
  done | sort -k2
}

for a in $(cd "$reference" && find lib xtensa-lx106-elf/lib -name '*.a' | sort); do
  case $a in
    # Host libraries for gdb, not part of our packages
    *libcc1* | *libcp1*) continue ;;
  esac
  if [ ! -f "$built/$a" ]; then
    echo "MISSING   $a"
    failed=1
    continue
  fi
  n=$(echo "$a" | tr '/' '_')
  hash_members "$reference/$a" "$work/r/$n" >"$work/r.$n.txt"
  hash_members "$built/$a" "$work/b/$n" >"$work/b.$n.txt"
  unexpected=0
  # A "*" entry allows changed members, never missing or extra ones
  if ! diff <(awk '{print $2}' "$work/r.$n.txt") <(awk '{print $2}' "$work/b.$n.txt") >/dev/null; then
    echo "MEMBERS   $a has different members than the reference"
    unexpected=1
  fi
  for m in $(diff "$work/r.$n.txt" "$work/b.$n.txt" | sed -n 's/^[<>] [0-9a-f]*  //p' | sort -u); do
    if is_expected "$a" "$m"; then
      echo "CHANGED   $a $m (expected)"
    else
      echo "DIFFERS   $a $m"
      unexpected=1
    fi
  done
  if [ $unexpected = 0 ]; then
    echo "IDENTICAL $a ($(wc -l <"$work/r.$n.txt" | tr -d ' ') objects, apart from expected changes)"
  else
    failed=1
  fi
done

for dir in xtensa-lx106-elf/include lib/gcc/xtensa-lx106-elf/10.3.0/include include/xtensa; do
  unexpected=0
  for f in $( (cd "$reference/$dir" && find . -type f; cd "$built/$dir" && find . -type f) | sort -u); do
    f=${f#./}
    cmp -s "$reference/$dir/$f" "$built/$dir/$f" && continue
    if is_expected "$dir" "$f"; then
      echo "CHANGED   $dir/$f (expected)"
    else
      echo "DIFFERS   $dir/$f"
      unexpected=1
    fi
  done
  if [ $unexpected = 0 ]; then
    echo "IDENTICAL $dir (apart from expected changes)"
  else
    failed=1
  fi
done

# The RAM reductions in README.md, which a "*" entry would not notice going away
check_symbol() { # <symbol> <size in hex> <section prefix>
  local section size
  read -r section size < <("$bin-objdump" -t "$built/xtensa-lx106-elf/lib/libc.a" 2>/dev/null |
    awk -v s="$1" '$NF == s && $(NF-2) != "*UND*" {print $(NF-2), $(NF-1); exit}')
  if [ -n "$size" ] && [ $((16#$size)) = $((16#$2)) ] && [[ $section == "$3"* ]]; then
    echo "SYMBOL    $1 0x$2 in $section"
  else
    echo "SYMBOL    $1 is 0x${size:-missing} in ${section:-no section}, expected 0x$2 in $3"
    failed=1
  fi
}
check_symbol impure_data 60 .data
check_symbol __global_locale 48 .irom.text

# An entry that no longer differs is stale
while read -r entry; do
  [ -z "$entry" ] && continue
  if ! grep -qxF "$entry" "$seen"; then
    echo "UNCHANGED $entry is listed in device-changes.txt but matches the reference"
    failed=1
  fi
done <<<"$expected"

exit $failed
