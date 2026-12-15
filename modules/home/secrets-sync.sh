# secrets-sync — keep ~/.secrets.zsh in step across workstations through Vaultwarden.
#
#   secrets-sync status        compare this machine, the vault, and the last sync — prints hashes only
#   secrets-sync pull          vault -> ~/.secrets.zsh, refusing to overwrite local edits not yet pushed
#   secrets-sync push          ~/.secrets.zsh -> vault, refusing to overwrite another machine's push
#   secrets-sync push --force  push even though the vault moved on (after merging by hand)
#
# Vaultwarden is the store, as the atlas note `secrets.md` decides; the file on each machine is a
# copy, and a full one, which is the point: losing the vault must not lose the restic password that
# restores it. The break-glass set still needs a copy outside both (secrets.md).
#
# Layout in the vault: folder `secrets.zsh`, Login items `part 01`, `part 02`, ... The file is split
# into CHUNK-byte pieces and each is stored **base64** in the item's notes. Base64 because rbw drops
# every line starting with `#` from what it is given (its edit format treats them as comments), and
# this file is half comments — found by the read-back check on the first test, 2026-12-15. The size
# because Vaultwarden caps an encrypted note at 10,000 characters, and base64 twice (ours, then the
# cipher's) grows 4,000 bytes to about 7,300. Recovering by hand from the web vault is therefore:
# copy each part's notes in order, `base64 -d`, concatenate. Each part's password field is a header,
# `secrets-sync sha256:<hash of the whole file> part <i> of <n>`, so a pull can tell a complete,
# consistent set from a half-finished push, and refuses anything else.
#
# `<file>.synced` holds the hash of the content this machine last pushed or pulled. It is what lets
# pull tell "the vault moved on" from "I edited locally", in the way git tells a fast-forward from
# a conflict. No value is ever printed: only hashes, sizes and counts.
#
# `rbw add` reads the item from stdin when stdin is not a terminal (it opens $EDITOR only on a tty):
# first line the password, the rest the notes. Everything temporary is 0600 in a 0700 directory,
# removed on exit.

FOLDER="${SECRETS_SYNC_FOLDER:-secrets.zsh}"
FILE="${SECRETS_FILE:-$HOME/.secrets.zsh}"
STATE="$FILE.synced"
CHUNK=4000
TAG="secrets-sync"

umask 077
tmp=$(mktemp -d "${TMPDIR:-/tmp}/secrets-sync.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

die() { echo "secrets-sync: $*" >&2; exit 1; }
say() { echo "secrets-sync: $*"; }
sha() { sha256sum "$1" | cut -d' ' -f1; }
short() { printf '%s' "${1:0:12}"; }
show() { if [ -n "$1" ]; then short "$1"; else printf '%s' "$2"; fi; }   # $1 = hash, $2 = text if empty

unlock() {
  rbw unlocked >/dev/null 2>&1 || rbw unlock || die "vault is locked (rbw unlock failed)"
  rbw sync || die "rbw sync failed — is Vaultwarden reachable?"
}

# Item ids in the folder, one per line, ordered by name (part 01, part 02, ...).
part_ids() {
  rbw list --raw > "$tmp/list" || die "rbw list failed"
  jq -r --arg f "$FOLDER" '[.[] | select(.folder == $f)] | sort_by(.name) | .[].id' "$tmp/list"
  rm -f "$tmp/list"
}

# Reassemble the vault copy into $tmp/vault. Returns 1 if the folder holds nothing.
fetch_vault() {
  local ids id hdr want="" n=0 i=0
  ids=$(part_ids)
  [ -n "$ids" ] || return 1
  n=$(printf '%s\n' "$ids" | wc -l | tr -d ' ')
  : > "$tmp/vault"
  for id in $ids; do
    i=$((i + 1))
    rbw get --raw "$id" > "$tmp/item"
    hdr=$(jq -r '.data.password // ""' "$tmp/item")
    case "$hdr" in
      "$TAG sha256:"*" part $i of $n") ;;
      *) die "vault part $i of $n has an unexpected header — a half-finished push? Fix with: secrets-sync push --force" ;;
    esac
    local h=${hdr#"$TAG sha256:"}; h=${h%% *}
    [ -z "$want" ] && want=$h
    [ "$h" = "$want" ] || die "vault parts come from different pushes — fix with: secrets-sync push --force"
    jq -r '.notes // ""' "$tmp/item" | base64 -d >> "$tmp/vault" \
      || die "vault part $i of $n is not valid base64"
  done
  rm -f "$tmp/item"
  [ "$(sha "$tmp/vault")" = "$want" ] || die "vault copy does not match its own checksum — not trusting it"
}

# Split $FILE into $tmp/part.00, part.01, ... of at most CHUNK bytes. Bytes, not lines: base64
# makes line boundaries irrelevant.
split_file() {
  rm -f "$tmp"/part.*
  split -b "$CHUNK" -d -a 2 "$FILE" "$tmp/part." || die "could not split $FILE"
}

# First line of the content file is the password, the rest the notes.
write_item() { # $1 = name, $2 = content file
  rbw add --folder "$FOLDER" "$1" < "$2" >/dev/null || die "rbw add '$1' failed"
}

cmd_status() {
  unlock
  local l="" v="" s=""
  [ -f "$FILE" ] && l=$(sha "$FILE")
  fetch_vault && v=$(sha "$tmp/vault")
  [ -f "$STATE" ] && s=$(cat "$STATE")
  say "local  $(show "$l" '(no file)')"
  say "vault  $(show "$v" '(empty)')"
  say "synced $(show "$s" '(never on this machine)')"
  if [ -n "$l" ] && [ "$l" = "$v" ]; then say "in step"
  elif [ -z "$v" ]; then say "vault is empty — secrets-sync push"
  elif [ -z "$l" ] || [ "$l" = "$s" ]; then say "vault is newer — secrets-sync pull"
  elif [ "$v" = "$s" ]; then say "local edits not in the vault — secrets-sync push"
  else say "both changed since the last sync — pull writes the vault copy beside yours to merge"
  fi
}

cmd_pull() {
  unlock
  fetch_vault || die "the vault folder '$FOLDER' is empty — push from a machine that has the file"
  local v l="" s=""
  v=$(sha "$tmp/vault")
  zsh -n "$tmp/vault" || die "the vault copy does not parse as zsh — not installing it"
  if [ ! -f "$FILE" ]; then
    install -m 600 "$tmp/vault" "$FILE.new" && mv "$FILE.new" "$FILE"
    echo "$v" > "$STATE"
    say "installed $FILE from the vault ($(short "$v"), $(wc -l < "$FILE" | tr -d ' ') lines)"
    return
  fi
  l=$(sha "$FILE")
  [ -f "$STATE" ] && s=$(cat "$STATE")
  if [ "$l" = "$v" ]; then
    echo "$v" > "$STATE"; say "already in step ($(short "$v"))"
  elif [ "$l" = "$s" ]; then
    cp -p "$FILE" "$FILE.prev"
    install -m 600 "$tmp/vault" "$FILE.new" && mv "$FILE.new" "$FILE"
    echo "$v" > "$STATE"
    say "updated $FILE $(short "$l") -> $(short "$v"); the previous copy is $FILE.prev"
  elif [ "$v" = "$s" ]; then
    die "$FILE has edits that are not in the vault — run: secrets-sync push"
  else
    install -m 600 "$tmp/vault" "$FILE.vault"
    die "both $FILE and the vault changed since this machine last synced. The vault copy is in $FILE.vault — merge it into $FILE by hand, then: secrets-sync push --force"
  fi
}

cmd_push() {
  local force=${1:-}
  [ -f "$FILE" ] || die "no $FILE to push"
  zsh -n "$FILE" || die "$FILE does not parse as zsh — fix it first (a missing quote swallows the next line)"
  unlock
  local l v="" s="" ids id n i p parts
  l=$(sha "$FILE")
  [ -f "$STATE" ] && s=$(cat "$STATE")
  # --force does not read the vault first: it may be the broken thing being replaced
  if [ "$force" != "--force" ] && fetch_vault; then
    v=$(sha "$tmp/vault")
    if [ "$v" = "$l" ]; then echo "$l" > "$STATE"; say "vault already holds this ($(short "$l"))"; return; fi
    if [ "$v" != "$s" ]; then
      die "the vault changed since this machine last synced (vault $(short "$v"), last sync $(show "$s" never)). Run secrets-sync pull, or push --force if you merged by hand"
    fi
  fi
  split_file
  parts=("$tmp"/part.??)
  n=${#parts[@]}
  # remove the old parts first: a crash in between leaves the vault incomplete, which pull refuses,
  # while this machine still has the file
  ids=$(part_ids)
  for id in $ids; do rbw remove "$id" >/dev/null || die "rbw remove failed"; done
  i=0
  for p in "${parts[@]}"; do
    i=$((i + 1))
    { printf '%s sha256:%s part %d of %d\n' "$TAG" "$l" "$i" "$n"; base64 -w 76 "$p"; } > "$tmp/content"
    write_item "$(printf 'part %02d' "$i")" "$tmp/content"
  done
  rm -f "$tmp/content" "$tmp"/part.*
  # read it back: only a round trip proves the vault holds what this machine has
  rbw sync
  fetch_vault || die "pushed, but the vault reads back empty"
  [ "$(sha "$tmp/vault")" = "$l" ] || die "pushed, but the vault reads back different — investigate before trusting it"
  echo "$l" > "$STATE"
  say "pushed $(short "$l") as $n part(s), read back and verified"
}

case "${1:-status}" in
  status) cmd_status ;;
  pull)   cmd_pull ;;
  push)   cmd_push "${2:-}" ;;
  *)      die "usage: secrets-sync status|pull|push [--force]" ;;
esac
