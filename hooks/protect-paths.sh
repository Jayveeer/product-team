#!/usr/bin/env bash
# PreToolUse hook: block writes to protected paths.
#
# Input: Claude Code PreToolUse JSON on stdin
#   {"tool_name":..., "tool_input":{"file_path"|"notebook_path"|"command":...}, "cwd":...}
# Env:   PT_PROTECT  colon-separated globs relative to the project (cwd).
#                    `**` matches across directories, `*` and `?` within one.
# Exit:  2 + stderr "pt: <path> is protected for this role" when blocked; 0 otherwise.
#
# Bash commands are checked with a token heuristic, not a shell parser: a
# command is blocked when it both names a protected path (or a parent of one,
# or a wildcard that could expand to one) and contains a write form. False
# positives are accepted; scripts/pt-integrity.sh catches anything that slips by.
#
# bash 3.2 / BSD userland compatible (macOS).

PT_DEFAULT_PROTECT='tests/e2e/**:.product-team/**:.github/workflows/**:playwright.config.*'

pt_lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# Glob -> anchored ERE. `dir/**` also matches `dir` itself; `**/` may match nothing.
pt_glob_to_regex() {
  local g="$1" re="" c i n=${#1}
  i=0
  while [ "$i" -lt "$n" ]; do
    c="${g:$i:1}"
    if [ "$c" = "*" ] && [ "${g:$((i + 1)):1}" = "*" ]; then
      if [ "${g:$((i + 2)):1}" = "/" ]; then
        re="$re(.*/)?"; i=$((i + 3))
      else
        re="$re.*"; i=$((i + 2))
      fi
      continue
    fi
    case "$c" in
      "*") re="$re[^/]*" ;;
      "?") re="$re[^/]" ;;
      /)
        if [ "${g:$((i + 1)):2}" = "**" ] && [ $((i + 3)) -eq "$n" ]; then
          re="$re(/.*)?"; i=$((i + 3)); continue
        fi
        re="$re/" ;;
      [].\[\$^+\(\)\{\}\|\\]) re="$re\\$c" ;;
      *) re="$re$c" ;;
    esac
    i=$((i + 1))
  done
  printf '^%s$' "$re"
}

# Literal prefix of a glob (text before the first wildcard).
pt_glob_prefix() { local g="$1"; g="${g%%[*?[]*}"; printf '%s' "$g"; }

# Lexically normalise an absolute path (resolve ., .., duplicate slashes).
pt_normalize() {
  local p="$1" out="" seg IFS=/
  set -f
  for seg in $p; do
    case "$seg" in
      "" | .) ;;
      ..) out="${out%/*}" ;;
      *) out="$out/$seg" ;;
    esac
  done
  set +f
  printf '%s' "${out:-/}"
}

# Absolute, normalised form of path $1 relative to dir $2.
pt_abs() {
  case "$1" in
    /*) pt_normalize "$1" ;;
    "~") pt_normalize "$HOME" ;;
    "~/"*) pt_normalize "$HOME/${1#\~/}" ;;
    *) pt_normalize "$2/$1" ;;
  esac
}

# Path of absolute $1 relative to root $2: "." for the root itself, empty if outside.
pt_rel() {
  local p="$1" root="${2%/}"
  if [ "$p" = "$root" ] || [ -z "$root" -a "$p" = / ]; then printf '.'
  elif [ "${p#"$root"/}" != "$p" ]; then printf '%s' "${p#"$root"/}"
  fi
}

# pt_match <relpath> <globlist>: 0 if relpath matches any glob (case-insensitive,
# since macOS filesystems usually are). Reused by other modes.
pt_match() {
  local rel g re IFS=:
  rel="$(pt_lower "$1")"
  [ -n "$rel" ] || return 1
  set -f
  for g in $2; do
    [ -n "$g" ] || continue
    re="$(pt_glob_to_regex "$(pt_lower "$g")")"
    if [[ $rel =~ $re ]]; then set +f; return 0; fi
  done
  set +f
  return 1
}

# pt_touches <relpath> <globlist>: like pt_match but also true when relpath is a
# parent directory of a protected glob (e.g. `tests` for `tests/e2e/**`), or
# when relpath is a wildcard pattern that could expand to a protected path.
pt_touches() {
  local rel g pre lit IFS=:
  rel="$(pt_lower "$1")"
  [ -n "$rel" ] || return 1
  pt_match "$rel" "$2" && return 0
  set -f
  for g in $2; do
    [ -n "$g" ] || continue
    pre="$(pt_lower "$(pt_glob_prefix "$g")")"
    case "$rel" in
      *[*?[]*)
        lit="$(pt_glob_prefix "$rel")"
        lit="${lit#./}"
        [ "$lit" = "." ] && lit=""
        [ -z "$lit" ] && { set +f; return 0; }
        if [ "${pre#"$lit"}" != "$pre" ] || [ "${lit#"$pre"}" != "$lit" ]; then set +f; return 0; fi
        ;;
      .) set +f; return 0 ;;
      *)
        if [ "${pre#"$rel"/}" != "$pre" ]; then set +f; return 0; fi
        ;;
    esac
  done
  set +f
  return 1
}

# Relative forms of absolute path $1 against the project root and the cwd,
# logical and physical. Echoes one per line (empty when outside that root).
pt_rel_forms() {
  local abs="$1" dir base phys r
  for r in "$PT_ROOT" "$PT_ROOT_PHYS" "$PT_CWD" "$PT_CWD_PHYS"; do
    pt_rel "$abs" "$r"; echo
  done
  # Resolve symlinks in the existing parent directory.
  dir="$abs"
  while [ -n "$dir" ] && [ ! -d "$dir" ]; do dir="${dir%/*}"; done
  [ -n "$dir" ] || dir=/
  phys="$(cd "$dir" 2>/dev/null && pwd -P)" || return 0
  base="${abs#"$dir"}"
  phys="$(pt_normalize "$phys$base")"
  pt_rel "$phys" "$PT_ROOT_PHYS"; echo
  pt_rel "$phys" "$PT_CWD_PHYS"; echo
}

pt_block() {
  echo "pt: $1 is protected for this role" >&2
  exit 2
}

pt_block_lead() {
  echo "pt: \`$1\` is reserved for the lead: commands that rewrite history or the working tree (git reset --hard/checkout/restore/clean/stash/apply/am/merge/pull/rebase/revert/cherry-pick/switch -f, patch) are not allowed for this role. Ask the lead." >&2
  exit 2
}

# --- write-form detection for Bash commands ---------------------------------
pt_has_write_form() {
  local cmd="$1" t has_sed=0 has_git=0 inplace=0 gitw=0 has_prettier=0 short_w=0
  # Drop harmless redirections before looking for `>`.
  cmd="$(printf '%s' "$cmd" | sed -E 's/[0-9]*>&[0-9-]+//g; s/&?[0-9]*>>?[[:space:]]*\/dev\/null//g')"
  case "$cmd" in *">"*) return 0 ;; esac
  set -f
  for t in $(printf '%s' "$cmd" | tr ';|&()<>{}`"\\\047\t\n' '                ' ); do
    t="${t##*/}"  # /bin/rm -> rm
    case "$t" in
      rm | rmdir | unlink | shred | mv | cp | ln | install | rsync | dd | tee | truncate | touch | \
        chmod | chown | patch | ed | ex | vi | vim | nvim | nano | emacs | \
        python | python2 | python3 | node | deno | bun | perl | ruby | php | \
        tar | unzip | curl | wget | -delete | --write | --fix | inplace | --in-place)
        set +f; return 0 ;;
      ditto | --in-place=*) set +f; return 0 ;;
      sed | gsed) has_sed=1 ;;
      prettier) has_prettier=1 ;;
      git) has_git=1 ;;
      checkout | restore | rm | mv | apply | reset | stash | clean | am | cherry-pick | revert | switch) gitw=1 ;;
      -i* | -[a-zA-Z]*i*) inplace=1 ;;
    esac
    case "$t" in -w | -[a-zA-Z]*w*) short_w=1 ;; esac
  done
  set +f
  [ "$has_sed" = 1 ] && [ "$inplace" = 1 ] && return 0
  [ "$has_git" = 1 ] && [ "$gitw" = 1 ] && return 0
  [ "$has_prettier" = 1 ] && [ "$short_w" = 1 ] && return 0
  return 1
}

# Candidate path tokens of a command, one per line: every word with quotes
# removed and split on whitespace and shell operators, plus every quoted
# string kept whole (so quoted paths with spaces survive).
pt_bash_tokens() {
  local cmd="$1"
  printf '%s' "$cmd" | tr -d '"\047\\' | tr ';|&()<>={},` \t' '\n\n\n\n\n\n\n\n\n\n\n\n\n'
  echo
  printf '%s' "$cmd" | grep -oE "\"[^\"]*\"|'[^']*'" | sed -E 's/^.(.*).$/\1/' \
    | tr ';|&()<>={},`\t' '\n\n\n\n\n\n\n\n\n\n\n\n'
}

# pt_token_touches <token>: 0 if the token names a protected path, a parent of
# one, or an ancestor of the project root / cwd.
pt_token_touches() {
  local t="$1" abs rel s
  [ -n "$t" ] || return 1
  abs="$(pt_abs "$t" "$PT_CWD")"
  # An ancestor of the project (e.g. `..`, `/`) contains every protected path.
  if [ "$abs" = / ] || [ "${PT_CWD#"$abs"/}" != "$PT_CWD" ] || [ "${PT_ROOT#"$abs"/}" != "$PT_ROOT" ]; then
    return 0
  fi
  # The token as a project path (also with leading ./ and ../ dropped, since
  # an earlier `cd` may have moved the shell; we do not track cd).
  s="$t"
  while :; do
    case "$s" in ./*) s="${s#./}" ;; ../*) s="${s#../}" ;; *) break ;; esac
  done
  while IFS= read -r rel; do
    pt_touches "$rel" "$PT_LIST" && return 0
  done <<EOF
$(pt_rel_forms "$abs")
$s
EOF
  # Any tail of the token that is itself a protected path, e.g.
  # `other/dir/tests/e2e/x` or a quoted path whose head we could not place.
  s="$t"
  while [ "${s#*/}" != "$s" ]; do
    s="${s#*/}"
    pt_match "$s" "$PT_LIST" && return 0
  done
  return 1
}

# Echo the first token of the command that touches a protected path.
pt_bash_protected_token() {
  local t
  while IFS= read -r t; do
    if pt_token_touches "$t"; then printf '%s' "$t"; return 0; fi
  done <<EOF
$(pt_bash_tokens "$1")
EOF
  return 1
}

# Command words, quotes and backslashes removed, one per line; shell
# separators (; | & ( ) newline) become a lone ";" so segments can be told apart.
pt_bash_words() {
  printf '%s' "$1" | tr -d '"\047\\' | sed -E 's/(\|\||&&|[;|&()`])/ ; /g' | tr ' \t\n' '\n\n\n' | grep -v '^$'
}

# Tools that rewrite protected artefacts without naming them as plain paths.
# Echoes a description and returns 0 when one is found.
pt_bash_tool_rewrite() {
  local w prev="" has_pw=0 upd=0 val
  while IFS= read -r w; do
    case "$w" in
      */playwright | playwright | @playwright/test) has_pw=1 ;;
      -u | --update-snapshots | --update-snapshots=*) upd=1 ;;
    esac
    # -o/--output next to (or attached to) a protected path.
    case "$prev" in
      -o | -O | --output | --out | --outfile | --out-file | --output-file | --outdir | --out-dir)
        if pt_token_touches "$w"; then printf '%s' "$prev $w"; return 0; fi ;;
    esac
    case "$w" in
      --output=* | --out=* | --outfile=* | --out-file=* | --output-file=* | --outdir=* | --out-dir=*)
        val="${w#*=}"
        if pt_token_touches "$val"; then printf '%s' "$w"; return 0; fi ;;
      -o?*)
        val="${w#-o}"
        case "$val" in */* | .*) if pt_token_touches "$val"; then printf '%s' "$w"; return 0; fi ;; esac ;;
    esac
    [ "$w" = ";" ] && { [ "$has_pw" = 1 ] && [ "$upd" = 1 ] && break; has_pw=0; upd=0; }
    prev="$w"
  done <<EOF
$(pt_bash_words "$1")
EOF
  if [ "$has_pw" = 1 ] && [ "$upd" = 1 ]; then
    printf 'playwright --update-snapshots (e2e snapshots, tests/e2e/**)'; return 0
  fi
  return 1
}

# History / working-tree rewriting commands reserved for the lead, path or not.
# Echoes the offending command and returns 0 when found.
pt_bash_lead_only() {
  local w state=start sub="" args="" skip=0
  # state: start (looking for command word), git (after `git`, skipping
  # global options), sub (collecting the git subcommand's args), other.
  while IFS= read -r w; do
    if [ "$w" = ";" ]; then
      pt_git_reserved "$sub" "$args" && { printf 'git %s%s' "$sub" "$args"; return 0; }
      state=start; sub=""; args=""; skip=0
      continue
    fi
    case "$state" in
      start)
        case "${w##*/}" in
          sudo | env | command | exec | nohup | time | xargs | nice | -c | -*) ;;
          bash | sh | zsh | dash) ;;
          *=*) ;;
          git) state=git ;;
          patch) printf 'patch'; return 0 ;;
          *) state=other ;;
        esac ;;
      git)
        if [ "$skip" = 1 ]; then skip=0; continue; fi
        case "$w" in
          -C | -c | --git-dir | --work-tree | --namespace) skip=1 ;;
          -*) ;;
          *) sub="$w"; state=sub ;;
        esac ;;
      sub) args="$args $w" ;;
      other) [ "${w##*/}" = git ] && state=git ;;
    esac
  done <<EOF
$(pt_bash_words "$1")
EOF
  pt_git_reserved "$sub" "$args" && { printf 'git %s%s' "$sub" "$args"; return 0; }
  return 1
}

# pt_git_reserved <subcommand> <args>: 0 if this git invocation is lead-only.
pt_git_reserved() {
  local sub="$1" args=" $2 " first
  case "$sub" in
    checkout | restore | clean | apply | am | merge | pull | rebase | revert | cherry-pick) return 0 ;;
    reset)
      case "$args" in *" --hard "* | *" --merge "* | *" --keep "*) return 0 ;; esac ;;
    stash)
      first="${2# }"; first="${first%% *}"
      case "$first" in list | show) ;; *) return 0 ;; esac ;;
    switch)
      case "$args" in *" -f "* | *" --force "* | *" --discard-changes "*) return 0 ;; esac ;;
  esac
  return 1
}

# Integrity snapshots are lead-only: block any command that mentions both
# pt-integrity and snapshot (any path form, wrapper, `bash -c`, variable
# indirection). `pt-integrity.sh verify` stays allowed.
pt_bash_integrity_snapshot() {
  case "$1" in *pt-integrity*) ;; *) return 1 ;; esac
  case "$1" in *snapshot*) return 0 ;; esac
  return 1
}

# The lead-only fingerprint copy (~/.product-team-runs, see
# scripts/pt-integrity.sh) is protected wherever it is named: its name in any
# path form, a wildcard that could expand to it, or a bare home dir token.
PT_RUNS=.product-team-runs
pt_runs_token() {
  local seg pre IFS=/
  case "$1" in
    *"$PT_RUNS"*) return 0 ;;
    "~" | "~/" | '$HOME' | '$HOME/' | '${HOME}' | '${HOME}/' | "$HOME" | "$HOME/") return 0 ;;
  esac
  set -f
  for seg in $1; do
    case "$seg" in
      .*[*?[]*)
        pre="${seg%%[*?[]*}"
        case "$PT_RUNS" in "$pre"*) set +f; return 0 ;; esac ;;
    esac
  done
  set +f
  return 1
}
pt_bash_runs_hit() {
  local t
  set -f
  for t in $(printf '%s' "$1" | tr ';|&()<>{}`"\\\047\t\n' '                '); do
    pt_runs_token "$t" && { set +f; printf '%s' "$t"; return 0; }
  done
  set +f
  return 1
}

# --- main -------------------------------------------------------------------
pt_main() {
  local input tool path cmd hit abs rel
  input="$(cat)"
  tool="$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null)"
  if [ -z "$tool" ]; then
    echo "pt: could not read hook input; blocking to be safe" >&2
    exit 2
  fi
  PT_CWD="$(printf '%s' "$input" | jq -r '.cwd // empty')"
  [ -n "$PT_CWD" ] || PT_CWD="$PWD"
  PT_CWD="$(pt_normalize "$PT_CWD")"
  PT_CWD_PHYS="$(cd "$PT_CWD" 2>/dev/null && pwd -P)" || PT_CWD_PHYS="$PT_CWD"
  # Project root: $CLAUDE_PROJECT_DIR, else the git top level, else cwd.
  # Protected globs are checked against both the root and the cwd.
  PT_ROOT="${CLAUDE_PROJECT_DIR:-}"
  [ -n "$PT_ROOT" ] || PT_ROOT="$(git -C "$PT_CWD" rev-parse --show-toplevel 2>/dev/null)"
  [ -n "$PT_ROOT" ] || PT_ROOT="$PT_CWD"
  PT_ROOT="$(pt_normalize "$PT_ROOT")"
  PT_ROOT_PHYS="$(cd "$PT_ROOT" 2>/dev/null && pwd -P)" || PT_ROOT_PHYS="$PT_ROOT"
  PT_LIST="${PT_PROTECT:-$PT_DEFAULT_PROTECT}"

  case "$tool" in
    Edit | Write | MultiEdit | NotebookEdit)
      path="$(printf '%s' "$input" | jq -r '.tool_input.file_path // .tool_input.notebook_path // empty')"
      [ -n "$path" ] || exit 0
      abs="$(pt_abs "$path" "$PT_CWD")"
      case "$abs/" in */"$PT_RUNS"/*) pt_block "$path" ;; esac
      while IFS= read -r rel; do
        pt_match "$rel" "$PT_LIST" && pt_block "$path"
      done <<EOF
$(pt_rel_forms "$abs")
EOF
      ;;
    Bash)
      cmd="$(printf '%s' "$input" | jq -r '.tool_input.command // empty')"
      [ -n "$cmd" ] || exit 0
      if pt_bash_integrity_snapshot "$cmd"; then
        echo "pt: integrity snapshots are lead-only" >&2
        exit 2
      fi
      if pt_has_write_form "$cmd"; then
        hit="$(pt_bash_protected_token "$cmd")" && pt_block "$hit"
        hit="$(pt_bash_runs_hit "$cmd")" && pt_block "$hit"
      fi
      hit="$(pt_bash_tool_rewrite "$cmd")" && pt_block "$hit"
      hit="$(pt_bash_lead_only "$cmd")" && pt_block_lead "$hit"
      ;;
  esac
  exit 0
}

pt_main
