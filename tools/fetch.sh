#!/usr/bin/env bash
# Sourced by the scripts that download something.

sha256_of() { local s; s="$(shasum -a 256 "$1" 2>/dev/null || sha256sum "$1")"; printf '%s' "${s%% *}"; }

# fetch <url> <sha256> <dest>: downloads once, checks the SHA-256, reuses after.
fetch() {
  if [ -f "$3" ] && [ "$(sha256_of "$3")" = "$2" ]; then return 0; fi
  local attempt
  for attempt in 1 2 3 4 5; do
    if curl -sSfL --connect-timeout 20 "$1" -o "$3.tmp"; then break; fi
    echo "download failed (attempt ${attempt}): $1" >&2
    sleep 3
  done
  if [ -z "$2" ] || [ ! -f "$3.tmp" ] || [ "$(sha256_of "$3.tmp")" != "$2" ]; then
    echo "checksum mismatch or no download: $1" >&2
    rm -f "$3.tmp"
    return 1
  fi
  mv "$3.tmp" "$3"
}
