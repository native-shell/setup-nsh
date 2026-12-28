#!/bin/sh
# Stand-in C compiler for type checks: preprocesses with the host's clang,
# "compiles" to empty files.
preprocess=
out=
prev=
for a in "$@"; do
  [ "$prev" = -o ] && out=$a
  case $a in -E) preprocess=1 ;; esac
  prev=$a
done
if [ -n "$preprocess" ]; then
  n=$#
  skip=
  while [ "$n" -gt 0 ]; do
    a=$1; shift; n=$((n - 1))
    if [ -n "$skip" ]; then skip=; continue; fi
    case $a in
      -arch|-isysroot|-target) skip=1 ;;
      --target=*|-m*|-fembed*) ;;
      *) set -- "$@" "$a" ;;
    esac
  done
  exec clang "$@"
fi
[ -n "$out" ] && : > "$out"
exit 0
