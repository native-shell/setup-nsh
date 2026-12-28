#!/bin/sh
# Stand-in archiver: every archive it is asked for is an empty one.
for a in "$@"; do
  case $a in *.a) printf '!<arch>\n' > "$a"; exit 0 ;; esac
done
exit 0
