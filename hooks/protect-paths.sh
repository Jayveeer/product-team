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

PT_DEFAULT_PROTECT='tests/e2e/**:.product-team/spec.md:.github/workflows/**:playwright.config.*'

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

# Relative forms of absolute path $1 against the project: logical and physical.
# Echoes one per line (may be empty if outside the project).
pt_rel_forms() {
  local abs="$1" dir base phys
  pt_rel "$abs" "$PT_CWD"; echo
  [ "$PT_CWD_PHYS" != "$PT_CWD" ] && { pt_rel "$abs" "$PT_CWD_PHYS"; echo; }
  # Resolve symlinks in the existing parent directory.
  dir="$abs"
  while [ -n "$dir" ] && [ ! -d "$dir" ]; do dir="${dir%/*}"; done
  [ -n "$dir" ] || dir=/
  phys="$(cd "$dir" 2>/dev/null && pwd -P)" || return 0
  base="${abs#"$dir"}"
  pt_rel "$(pt_normalize "$phys$base")" "$PT_CWD_PHYS"; echo
}

pt_block() {
  echo "pt: $1 is protected for this role" >&2
  exit 2
}

# --- write-form detection for Bash commands ---------------------------------
pt_has_write_form() {
  local cmd="$1" t has_sed=0 has_git=0 inplace=0 gitw=0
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
      sed | gsed) has_sed=1 ;;
      git) has_git=1 ;;
      checkout | restore | rm | mv | apply | reset | stash | clean | am | cherry-pick | revert | switch) gitw=1 ;;
      -i* | -[a-zA-Z]*i*) inplace=1 ;;
    esac
  done
  set +f
  [ "$has_sed" = 1 ] && [ "$inplace" = 1 ] && return 0
  [ "$has_git" = 1 ] && [ "$gitw" = 1 ] && return 0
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

# Echo the first token of the command that touches a protected path.
pt_bash_protected_token() {
  local cmd="$1" t abs rel s
  while IFS= read -r t; do
    [ -n "$t" ] || continue
    abs="$(pt_abs "$t" "$PT_CWD")"
    # An ancestor of the project (e.g. `..`, `/`) contains every protected path.
    if [ "${PT_CWD#"$abs"/}" != "$PT_CWD" ] || [ "$abs" = / ]; then
      printf '%s' "$t"; return 0
    fi
    # The token as a project path (also with leading ./ and ../ dropped, since
    # an earlier `cd` may have moved the shell; we do not track cd).
    s="$t"
    while :; do
      case "$s" in ./*) s="${s#./}" ;; ../*) s="${s#../}" ;; *) break ;; esac
    done
    while IFS= read -r rel; do
      if pt_touches "$rel" "$PT_LIST"; then printf '%s' "$t"; return 0; fi
    done <<EOF
$(pt_rel_forms "$abs")
$s
EOF
    # Any tail of the token that is itself a protected path, e.g.
    # `other/dir/tests/e2e/x` or a quoted path whose head we could not place.
    s="$t"
    while [ "${s#*/}" != "$s" ]; do
      s="${s#*/}"
      if pt_match "$s" "$PT_LIST"; then printf '%s' "$t"; return 0; fi
    done
  done <<EOF
$(pt_bash_tokens "$cmd")
EOF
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
  PT_LIST="${PT_PROTECT:-$PT_DEFAULT_PROTECT}"

  case "$tool" in
    Edit | Write | MultiEdit | NotebookEdit)
      path="$(printf '%s' "$input" | jq -r '.tool_input.file_path // .tool_input.notebook_path // empty')"
      [ -n "$path" ] || exit 0
      abs="$(pt_abs "$path" "$PT_CWD")"
      while IFS= read -r rel; do
        pt_match "$rel" "$PT_LIST" && pt_block "$path"
      done <<EOF
$(pt_rel_forms "$abs")
EOF
      ;;
    Bash)
      cmd="$(printf '%s' "$input" | jq -r '.tool_input.command // empty')"
      [ -n "$cmd" ] || exit 0
      pt_has_write_form "$cmd" || exit 0
      hit="$(pt_bash_protected_token "$cmd")" && pt_block "$hit"
      ;;
  esac
  exit 0
}

pt_main
