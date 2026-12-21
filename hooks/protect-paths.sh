#!/usr/bin/env bash
# PreToolUse hook: block writes to protected paths.
#
# Input: Claude Code PreToolUse JSON on stdin
#   {"tool_name":..., "tool_input":{"file_path"|"notebook_path"|"command":...}, "cwd":...}
# Env:   PT_PROTECT  colon-separated globs relative to the project (cwd).
#                    `**` matches across directories, `*` and `?` within one.
#        PT_ALLOW_ONLY (optional) colon-separated globs: the role may write ONLY
#                    inside these (project-root relative). Replaces the default
#                    PT_PROTECT list (an explicit PT_PROTECT still applies too).
#                    Set but empty = no writes inside the project at all.
#                    Write/Edit outside the project is allowed only in a temp
#                    folder (/tmp, $TMPDIR).
#                    Bash: a command with a write form is blocked when it names
#                    a project path outside the globs (paths outside the
#                    project, e.g. /tmp, stay allowed).
#        PT_GIT_DENY (optional) colon-separated git subcommands that are
#                    reserved for the lead for this role too, on top of the
#                    built-in list (e.g. `add:commit:stash` for pt-designer).
#                    `git stash list|show` stay allowed.
#        PT_DENY_READ (optional) colon-separated globs the role may not read
#                    via Read, Grep, Glob or Bash. A glob without `/` matches
#                    the file name at any depth (`*.js`); PT_ALLOW_ONLY globs
#                    are exempt. Grep/Glob and recursive Bash searches (grep -r,
#                    rg, find, ...) over a directory that may hold denied files
#                    are blocked too, and so are git commands that print
#                    source (show, blame, diff without --stat, log -p).
#                    Text that a heredoc only writes to a file is not judged
#                    (the Write tool's text is not either).
# Exit:  2 + stderr "pt: <path> is protected for this role" (or "... is not
#        readable for this role ...") when blocked; 0 otherwise.
#
# Bash commands are checked with a token heuristic, not a shell parser: a
# command is blocked when it both names a protected path (or a parent of one,
# or a wildcard that could expand to one) and contains a write form. False
# positives are accepted; scripts/pt-integrity.sh catches anything that slips by.
# A slash-only word (`/`, `//`) in a writing command means the filesystem
# root, except inside interpreter code (`node -e 'a / 2'`) and data heredoc
# bodies (`grid-column: 1 / -1`), which pt_strip_code blanks out first.
# Accepted limitation: writes performed from inside interpreter code
# (Python os.system / shutil, Node fs.rmSync / child_process, perl system)
# are not seen by this hook; only paths it can read in the command are.
# scripts/pt-integrity.sh (run by the lead after every builder run) is the
# backstop for protected files.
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
  local abs="$1" phys r
  for r in "$PT_ROOT" "$PT_ROOT_PHYS" "$PT_CWD" "$PT_CWD_PHYS"; do
    pt_rel "$abs" "$r"; echo
  done
  phys="$(pt_phys "$abs")" || return 0
  pt_rel "$phys" "$PT_ROOT_PHYS"; echo
  pt_rel "$phys" "$PT_CWD_PHYS"; echo
}

# Absolute path $1 with symlinks in its longest existing parent resolved.
pt_phys() {
  local abs="$1" dir base phys
  dir="$abs"
  while [ -n "$dir" ] && [ ! -d "$dir" ]; do dir="${dir%/*}"; done
  [ -n "$dir" ] || dir=/
  phys="$(cd "$dir" 2>/dev/null && pwd -P)" || return 1
  base="${abs#"$dir"}"
  pt_normalize "$phys$base"
}

# Project-root relative forms of absolute $1 (logical and physical), one per
# line, empty ones dropped. The allow-only and deny-read modes judge paths
# against the project root only, not the cwd.
pt_root_forms() {
  local abs="$1" phys
  {
    pt_rel "$abs" "$PT_ROOT"; echo
    pt_rel "$abs" "$PT_ROOT_PHYS"; echo
    if phys="$(pt_phys "$abs")"; then pt_rel "$phys" "$PT_ROOT_PHYS"; echo; fi
  } | grep -v '^$'
}

# 0 if absolute $1 is the project root, the cwd, or an ancestor of either.
pt_is_ancestor() {
  local a="$1" r
  [ "$a" = / ] && return 0
  for r in "$PT_ROOT" "$PT_ROOT_PHYS" "$PT_CWD" "$PT_CWD_PHYS"; do
    [ "$a" = "$r" ] && return 0
    [ "${r#"$a"/}" != "$r" ] && return 0
  done
  return 1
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

# 0 if the word is only slashes (`/`, `//`).
pt_slash_only() {
  case "$1" in /*) [ -z "$(printf '%s' "$1" | tr -d /)" ] ;; *) return 1 ;; esac
}

# The command with interpreter code and data heredoc bodies blanked out:
# the word after -e/-c/-p/--eval/--print of node, deno, bun, python*, perl,
# ruby, php becomes CODE, and heredoc bodies become blank, except when the
# heredoc feeds a shell (bash, sh, zsh, dash, ksh), whose body is commands.
# Nothing is blanked when the command pipes into a shell (`| bash`, `| env sh`,
# `| /bin/zsh`), and an unquoted backslash escapes the next character (so
# `node -e \"x; cp x / \"` is not code in quotes).
# Quotes are respected; everything else is kept as is.
# pt_strip_code <cmd> heredoc: blank only heredoc bodies that `cat` or `tee`
# writes out (`cat > /tmp/x.mjs <<EOF`); inline code and other bodies stay.
pt_strip_code() {
  # Output piped into a shell runs as commands: blank nothing.
  if printf '%s' "$1" | grep -qE '\|[[:space:]]*([^|;&[:space:]]+[[:space:]]+)*([^|;&[:space:]]*/)?(bash|sh|zsh|dash|ksh)([[:space:];&|]|$)'; then
    printf '%s' "$1"
    return 0
  fi
  printf '%s' "$1" | awk -v only="${2:-}" 'BEGIN { RS = "\001" }
    function basename(x) { sub(/^.*\//, "", x); return x }
    function endword(   b, d) {
      if (w == "") return
      b = w; gsub(/["\047\\]/, "", b)
      if (hdnext) {
        d = b; sub(/^-/, "", d); hdel = d; hdnext = 0; hdshell = (cmd ~ /^(bash|sh|zsh|dash|ksh)$/ || (only != "" && cmd !~ /^(cat|tee)$/))
        out = out w
      } else if (code) { out = out "CODE"; code = 0 }
      else {
        if (cmd == "" && b !~ /=/ && b !~ /^(sudo|env|command|exec|nohup|time|nice)$/) cmd = basename(b)
        else if (only == "" && cmd ~ /^(node|deno|bun|python[0-9.]*|perl|ruby|php)$/ && b ~ /^(-e|-c|-p|-E|--eval|--print|-ne|-pe|-lne|-lpe)$/) code = 1
        out = out w
      }
      w = ""
    }
    {
      s = $0; n = length(s); q = ""; w = ""; out = ""; cmd = ""; code = 0; hdnext = 0; hdel = ""; lt = 0
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (q != "") { w = w c; if (c == q) q = ""; else if (c == "\\" && q == "\"") { i++; w = w substr(s, i, 1) } ; continue }
        if (c == "\\") { w = w c substr(s, i + 1, 1); i++; lt = 0; continue } # escaped char, not a quote
        if (c == "\"" || c == "\047") { q = c; w = w c; lt = 0; continue }
        if (c == "<") { endword(); lt++; out = out c; if (lt == 2 && hdel == "") hdnext = 1; continue }
        if (hdnext && c == "-" && w == "") { out = out c; continue }
        if (c ~ /[ \t]/) { if (!(hdnext && w == "")) endword(); out = out c; continue }
        lt = 0
        if (c ~ /[;|&()\n]/) {
          endword(); out = out c
          if (c != "\n") { cmd = ""; code = 0 }
          if (c == "\n") {
            cmd = ""; code = 0
            if (hdel != "") {
              # skip the body up to and including the terminator line
              body = ""; j = i + 1
              while (j <= n) {
                k = index(substr(s, j), "\n"); line = (k ? substr(s, j, k - 1) : substr(s, j))
                t = line; sub(/^\t+/, "", t)
                body = body (t == hdel ? "" : (hdshell ? line : "")) "\n"
                j = (k ? j + k : n + 1)
                if (t == hdel) break
              }
              out = out body; i = j - 1; hdel = ""; hdshell = 0
            }
          }
          continue
        }
        w = w c
      }
      endword(); printf "%s", out
    }'
}

# Echo a slash-only word (`/`, `//`: the filesystem root) left in a writing
# command once interpreter code and data heredoc bodies are blanked out.
pt_bash_root_target() {
  local t
  while IFS= read -r t; do
    pt_slash_only "$t" && { printf '%s' "$t"; return 0; }
  done <<EOF
$(pt_bash_tokens "$(pt_strip_code "$1")")
EOF
  return 1
}

# Echo the first token of the command that touches a protected path.
# Slash-only tokens are left to pt_bash_root_target.
pt_bash_protected_token() {
  local t
  while IFS= read -r t; do
    pt_slash_only "$t" && continue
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
  if [ -n "${PT_GIT_DENY:-}" ] && [ -n "$sub" ] && [ "$sub" != stash ]; then
    case ":$PT_GIT_DENY:" in *":$sub:"*) return 0 ;; esac
  fi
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

# --- PT_ALLOW_ONLY mode ----------------------------------------------------
pt_allow_set() { [ -n "${PT_ALLOW_ONLY+x}" ]; }

# pt_write_allowed <abs>: 0 if every project-root form of the path is inside
# PT_ALLOW_ONLY (so a symlink out of an allowed dir is caught). Paths outside
# the project have no root form and are not allowed.
pt_write_allowed() {
  local rel n=0
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    n=$((n + 1))
    pt_match "$rel" "$PT_ALLOW_ONLY" || return 1
  done <<EOF
$(pt_root_forms "$1")
EOF
  [ "$n" -gt 0 ]
}

# pt_allow_candidate <token> <is-write-target>: 0 if the word should be judged
# as a path. Write targets (redirect targets, arguments of rm/cp/mv/tee/...)
# always are; other words only when they exist, or contain `/` with an
# existing parent. Flags, URLs, `$VAR`, `%`, `@pkg` and git ranges (a..b,
# a...b) never are.
pt_allow_candidate() {
  local t="$1" abs
  case "$t" in
    "" | -* | *://* | *'$'* | *%* | @*) return 1 ;;
    . | ..) return 0 ;;
    *[!/.]..*) return 1 ;;
  esac
  [ "$2" = 1 ] && return 0
  abs="$(pt_abs "$t" "$PT_CWD")"
  [ -e "$abs" ] && return 0
  case "$t" in */*) [ -d "${abs%/*}" ] && return 0 ;; esac
  return 1
}

# Words of a command for the allow-only check, one per line: quotes removed
# (a quoted string stays one word: its spaces and shell operators are
# stored as control chars \016-\033, newline included; see pt_unprotect), harmless
# redirections dropped, each redirection a lone ">", separators a lone ";".
pt_bash_wwords() {
  printf '%s' "$1" | awk 'BEGIN { SP = " \t>;|&()`<{}," }
    { out = ""; n = length($0)
      for (i = 1; i <= n; i++) {
        c = substr($0, i, 1)
        if (q == "") { if (c == "\"" || c == "\047") q = c }
        else if (c == q) q = ""
        else if ((k = index(SP, c)) > 0) c = sprintf("%c", k + 13)
        out = out c
      }
      # A newline inside quotes stays in the word (\033); outside it separates.
      if (q == "") print out; else printf "%s%c", out, 27 }' | tr '\n' ';' \
    | sed -E 's/[0-9]*>&[0-9-]+//g; s/&?[0-9]*>>?[[:space:]]*\/dev\/null//g' \
    | tr -d '"\047\\' \
    | sed -E 's/[0-9]*>>?/ > /g; s/(\|\||&&|[;|&()`<{},])/ ; /g' \
    | tr ' \t' '\n\n' | grep -v '^$'
}

# Echo the first path a writing command names that lies in the project (or
# at/above its root) but outside PT_ALLOW_ONLY. Paths outside the project
# (e.g. /tmp) are allowed.
pt_unprotect() {
  printf '%s' "$1" | tr '\016\017\020\021\022\023\024\025\026\027\030\031\032\033' ' \t>;|&()`<{},\n'
}

pt_bash_outside_allow() {
  local w cmdw="" redir=0 skip="" target abs t
  while IFS= read -r w; do
    case "$w" in
      ";") cmdw=""; redir=0; skip=""; continue ;;
      ">") redir=1; continue ;;
    esac
    case "$w" in *[[:cntrl:]]*) w="$(pt_unprotect "$w")" ;; esac
    target=0
    if [ "$redir" = 1 ]; then
      target=1; redir=0
    elif [ "$skip" = shell ]; then
      # bash -c '<code>': check the inner command the same way.
      skip=""; pt_bash_outside_allow "$w" && return 0; continue
    elif [ "$skip" = code ]; then
      # node -e / python -c '<code>': only dir/file paths inside it count.
      skip=""
      while IFS= read -r t; do
        pt_allow_candidate "$t" 0 || continue
        abs="$(pt_abs "$t" "$PT_CWD")"
        [ -n "$(pt_root_forms "$abs")" ] || continue
        pt_write_allowed "$abs" || { printf '%s' "$t"; return 0; }
      done <<EOP
$(printf '%s' "$w" | grep -oE '[A-Za-z0-9_.~-]*/[A-Za-z0-9_./-]+')
EOP
      continue
    elif [ -z "$cmdw" ]; then
      case "$w" in *=*) continue ;; esac # VAR=value prefix
      case "${w##*/}" in sudo | env | command | exec | nohup | time | nice | xargs) continue ;; esac
      case "$w" in *" "*) pt_bash_outside_allow "$w" && return 0; continue ;; esac # eval-like quoted command
      cmdw="${w##*/}"; continue
    else
      # Inline code / module name of an interpreter is not a path.
      case "$cmdw:$w" in
        bash:-c | sh:-c | zsh:-c | dash:-c) skip=shell; continue ;;
        node:-e | node:-p | node:--eval | node:--print | node:-r | node:--require | \
          python*:-c | python*:-m | perl:-e | perl:-E | ruby:-e | ruby:-r | php:-r)
          skip=code; continue ;;
      esac
      case "$w" in -*) continue ;; esac
      if [ "$cmdw" = eval ]; then pt_bash_outside_allow "$w" && return 0; continue; fi
      case "$cmdw" in
        tee | cp | mv | rm | rmdir | unlink | shred | touch | truncate | ln | install | \
          rsync | ditto | chmod | chown | dd | mkdir) target=1 ;;
      esac
    fi
    case "$w" in *=*) w="${w#*=}" ;; esac
    [ "$target" = 0 ] && pt_slash_only "$w" && continue
    pt_allow_candidate "$w" "$target" || continue
    abs="$(pt_abs "$w" "$PT_CWD")"
    if pt_is_ancestor "$abs"; then printf '%s' "$w"; return 0; fi
    [ -n "$(pt_root_forms "$abs")" ] || continue # outside the project
    pt_write_allowed "$abs" || { printf '%s' "$w"; return 0; }
  done <<EOF
$(pt_bash_wwords "$1")
EOF
  return 1
}

# 0 if <abs> is a scratch file: under a temp folder and, links resolved,
# outside the project.
pt_scratch() {
  local a="$1" p t
  [ -z "$(pt_root_forms "$a")" ] || return 1
  [ -L "$a" ] && return 1
  p="$(pt_phys "$a")"
  t="${TMPDIR:-/tmp}"; t="${t%/}"
  case "$p" in /tmp/* | /private/tmp/* | "$t"/* | "/private$t"/*) return 0 ;; esac
  return 1
}

# --- PT_DENY_READ mode -----------------------------------------------------
pt_block_read() {
  echo "pt: $1 is not readable for this role (judge the product through the browser, not its source)" >&2
  exit 2
}

# 0 if absolute $1 is / or a strict ancestor of the project root.
pt_above_root() {
  local a="$1"
  [ "$a" = / ] && return 0
  [ "${PT_ROOT#"$a"/}" != "$PT_ROOT" ] && return 0
  [ "${PT_ROOT_PHYS#"$a"/}" != "$PT_ROOT_PHYS" ] && return 0
  return 1
}

# pt_deny_match <rel>: 0 if rel matches PT_DENY_READ (globs without `/` match
# the file name at any depth) and is not exempt (PT_ALLOW_ONLY).
pt_deny_match() {
  local rel="$1" g hit=1 IFS=:
  [ -n "$rel" ] || return 1
  set -f
  for g in $PT_DENY_READ; do
    [ -n "$g" ] || continue
    case "$g" in
      */*) pt_match "$rel" "$g" && hit=0 ;;
      *) { pt_match "${rel##*/}" "$g" || pt_match "$rel" "$g"; } && hit=0 ;;
    esac
    [ "$hit" = 0 ] && break
  done
  set +f
  [ "$hit" = 0 ] || return 1
  pt_match "$rel" "${PT_ALLOW_ONLY:-}" && return 1
  return 0
}

# pt_dir_denied <rel>: 0 if a search over project directory rel may reach
# denied files.
pt_dir_denied() {
  local rel="$1" g pre IFS=:
  pt_match "$rel" "${PT_ALLOW_ONLY:-}" && return 1
  [ "$rel" = . ] && return 0
  pt_deny_match "$rel" && return 0
  set -f
  for g in $PT_DENY_READ; do
    [ -n "$g" ] || continue
    case "$g" in
      */*)
        pre="$(pt_lower "$(pt_glob_prefix "$g")")"
        if [ "${pre#"$(pt_lower "$rel")"/}" != "$pre" ]; then set +f; return 0; fi ;;
      *) set +f; return 0 ;; # a file-name glob can match anywhere below
    esac
  done
  set +f
  return 1
}

# pt_read_denied <abs> [dir]: 0 if reading the file (or, with "dir",
# searching below the directory) may expose denied files.
pt_read_denied() {
  local abs="$1" mode="$2" rel
  if [ "$mode" = dir ] && pt_above_root "$abs"; then return 0; fi
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    if [ "$mode" = dir ]; then
      pt_dir_denied "$rel" && return 0
    else
      pt_deny_match "$rel" && return 0
    fi
  done <<EOF
$(pt_root_forms "$abs")
EOF
  return 1
}

# Echo a git command that prints source files (show, blame, diff, log -p, ...).
# Summaries (--stat, --name-only, ...) are fine, and so is one that names only
# paths inside PT_ALLOW_ONLY or .product-team/.
pt_bash_git_source() {
  local w state="" sub="" prints=0 sum=0 other=0 paths=0 skip=0 p
  while IFS= read -r w; do
    if [ "$w" = ";" ]; then
      if [ "$prints" = 1 ] && [ "$sum" = 0 ] && { [ "$paths" = 0 ] || [ "$other" = 1 ]; }; then
        printf 'git %s' "$sub"; return 0
      fi
      state=""; sub=""; prints=0; sum=0; other=0; paths=0; skip=0; continue
    fi
    case "$state" in
      "") [ "${w##*/}" = git ] && state=git ;;
      git)
        if [ "$skip" = 1 ]; then skip=0; continue; fi
        case "$w" in
          -C | -c | --git-dir | --work-tree | --namespace) skip=1 ;;
          -*) ;;
          *)
            sub="$w"; state=args
            case "$sub" in
              show | blame | annotate | diff | cat-file | archive | format-patch | diff-tree | difftool) prints=1 ;;
            esac ;;
        esac ;;
      args)
        case "$w" in
          -p | -u | --patch | -U* | --unified* | -L* | --cc)
            case "$sub" in log | stash | reflog | whatchanged) prints=1 ;; esac ;;
          --stat | --stat=* | --shortstat | --numstat | --name-only | --name-status | --summary | -s | --no-patch) sum=1 ;;
          -*) ;;
          *)
            p="${w#*:}"
            if pt_match "$p" "${PT_ALLOW_ONLY:-}:.product-team/**"; then paths=1
            elif [ "$p" != "$w" ] || [ -e "$PT_ROOT/$p" ]; then other=1; fi ;;
        esac ;;
    esac
  done <<EOF
$(pt_bash_words "$1")
;
EOF
  return 1
}

# Bash: echo the first token that reads a denied path. Any command naming a
# denied path is blocked (cat, head, less, git show HEAD:x, node -e ...), and
# recursive searches (grep -r, rg, ag, ack, find, tree, ls -R, git grep) are
# blocked over directories that may hold denied files, including the
# implicit cwd when no path is given.
pt_bash_read_hit() {
  local cmd="$1" t p abs w cmdw="" rec=0 explicit=0
  while IFS= read -r w; do
    case "$w" in
      ";") cmdw="" ;;
      rg | ag | ack | find | tree) rec=1 ;;
      git) cmdw=git ;;
      grep | egrep | fgrep | ls)
        [ "$cmdw" = git ] && [ "$w" = grep ] && rec=1
        cmdw="$w" ;;
      --recursive | --dereference-recursive)
        case "$cmdw" in grep | egrep | fgrep | ls) rec=1 ;; esac ;;
      --*) ;;
      -*)
        case "$cmdw" in
          grep | egrep | fgrep) case "$w" in -*[rR]*) rec=1 ;; esac ;;
          ls) case "$w" in -*R*) rec=1 ;; esac ;;
        esac ;;
    esac
  done <<EOF
$(pt_bash_words "$cmd")
EOF
  while IFS= read -r t; do
    case "$t" in "" | -* | *://* | *'$'*) continue ;; esac
    # `playwright test acceptance.pt.mjs`: a bare name there filters test files.
    case "$cmd" in
      *"playwright test"*) case "$t" in */*) ;; *) [ -e "$PT_CWD/$t" ] || continue ;; esac ;;
    esac
    while IFS= read -r p; do
      [ -n "$p" ] || continue
      abs="$(pt_abs "$p" "$PT_CWD")"
      if pt_read_denied "$abs"; then printf '%s' "$p"; return 0; fi
      if [ -d "$abs" ] || pt_above_root "$abs"; then
        explicit=1
        if [ "$rec" = 1 ] && pt_read_denied "$abs" dir; then printf '%s' "$p"; return 0; fi
      elif [ -e "$abs" ]; then
        explicit=1
      fi
    done <<EOP
$(printf '%s\n' "$t" | tr ':' '\n')
EOP
  done <<EOF
$(pt_bash_tokens "$cmd")
EOF
  if [ "$rec" = 1 ] && [ "$explicit" = 0 ] && pt_read_denied "$PT_CWD" dir; then
    printf '%s (recursive search of the working directory)' "${PT_CWD##*/}"; return 0
  fi
  return 1
}

# Read / Grep / Glob under PT_DENY_READ.
pt_check_read_tools() { # tool input
  local tool="$1" input="$2" path pat abs full lit
  case "$tool" in
    Read)
      path="$(printf '%s' "$input" | jq -r '.tool_input.file_path // empty')"
      [ -n "$path" ] || return 0
      pt_read_denied "$(pt_abs "$path" "$PT_CWD")" && pt_block_read "$path" ;;
    Grep)
      path="$(printf '%s' "$input" | jq -r '.tool_input.path // empty')"
      abs="$(pt_abs "${path:-.}" "$PT_CWD")"
      if [ -d "$abs" ] || pt_above_root "$abs"; then
        pt_read_denied "$abs" dir && pt_block_read "${path:-.}"
      else
        pt_read_denied "$abs" && pt_block_read "$path"
      fi ;;
    Glob)
      path="$(printf '%s' "$input" | jq -r '.tool_input.path // empty')"
      pat="$(printf '%s' "$input" | jq -r '.tool_input.pattern // empty')"
      case "$pat" in
        /*) full="$pat" ;;
        *) full="${path:-.}/$pat" ;;
      esac
      # Search root = the literal directory before the first wildcard.
      lit="$(pt_glob_prefix "$full")"
      case "$lit" in */*) lit="${lit%/*}" ;; *) lit=. ;; esac
      [ -n "$lit" ] || lit=/
      pt_read_denied "$(pt_abs "$lit" "$PT_CWD")" dir && pt_block_read "$full" ;;
  esac
  return 0
}

# Drop `cd <root>` and `git -C <root>` where <root> is exactly the project
# root or the cwd (quoted, escaped or bare, with or without a trailing /).
# Agents habitually start commands with them; naming the root is not a write
# target, and relative paths after it resolve as before (both are checked
# against the root and the cwd). Only an exact match followed by a shell
# boundary is dropped, so `cd <root>/tests/e2e` or `cd "<root>"/x` still count.
pt_strip_cd_root() {
  local cmd="$1" r form pre pat rest next
  for r in "$PT_ROOT" "$PT_ROOT_PHYS" "$PT_CWD" "$PT_CWD_PHYS"; do
    [ -n "$r" ] && [ "$r" != / ] || continue
    for form in "\"$r\"" "\"$r/\"" "'$r'" "'$r/'" "${r// /\\ }" "${r// /\\ }/"; do
      for pre in "cd " "git -C "; do
        pat="$pre$form"
        rest="$cmd"
        cmd=""
        while [ "${rest#*"$pat"}" != "$rest" ]; do
          cmd="$cmd${rest%%"$pat"*}"
          rest="${rest#*"$pat"}"
          next="${rest:0:1}"
          case "$next" in
            "" | " " | ";" | "&" | "|" | ")" | $'\t' | $'\n')
              if [ "$pre" = "cd " ]; then cmd="$cmd:"; else cmd="${cmd}git"; fi ;;
            *) cmd="$cmd$pat" ;;
          esac
        done
        cmd="$cmd$rest"
      done
    done
  done
  printf '%s' "$cmd"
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
  # Allow-only replaces the default list; an explicit PT_PROTECT still applies.
  pt_allow_set && PT_LIST="${PT_PROTECT:-}"

  if [ -n "${PT_DENY_READ:-}" ]; then
    pt_check_read_tools "$tool" "$input"
    if [ "$tool" = Bash ]; then
      cmd="$(printf '%s' "$input" | jq -r '.tool_input.command // empty')"
      cmd="$(pt_strip_cd_root "$cmd")"
      cmd="$(pt_strip_code "$cmd" heredoc)"
      hit="$(pt_bash_git_source "$cmd")" && pt_block_read "$hit"
      hit="$(pt_bash_read_hit "$cmd")" && pt_block_read "$hit"
    fi
  fi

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
      if pt_allow_set && ! pt_write_allowed "$abs" && ! pt_scratch "$abs"; then pt_block "$path"; fi
      ;;
    Bash)
      cmd="$(printf '%s' "$input" | jq -r '.tool_input.command // empty')"
      [ -n "$cmd" ] || exit 0
      cmd="$(pt_strip_cd_root "$cmd")"
      # `for p in / /about; do curl ...$p`: a lone / there is a web path. Dropped only
      # when nothing in the command could delete or overwrite files with it.
      if printf '%s' "$cmd" | grep -qE '\bfor [A-Za-z_]+ in ' && printf '%s' "$cmd" | grep -qw curl \
        && ! printf '%s' "$cmd" | grep -qE '(^|[^A-Za-z_-])(rm|rmdir|unlink|shred|mv|cp|ln|install|rsync|dd|tee|truncate|touch|ditto|chmod|chown|mkdir|sed|find|tar|unzip|eval|bash|sh|zsh|xargs|python3?|node|perl|ruby|php|git)([^A-Za-z_-]|$)'; then
        cmd="$(printf '%s' "$cmd" | sed -E ':a
          s#(for [A-Za-z_]+ in ([^;]* )?)/([ ;])#\1:\3#;ta')"
      fi
      if pt_bash_integrity_snapshot "$cmd"; then
        echo "pt: integrity snapshots are lead-only" >&2
        exit 2
      fi
      if pt_has_write_form "$cmd"; then
        hit="$(pt_bash_root_target "$cmd")" && pt_block "$hit"
        hit="$(pt_bash_protected_token "$cmd")" && pt_block "$hit"
        hit="$(pt_bash_runs_hit "$cmd")" && pt_block "$hit"
        if pt_allow_set; then
          hit="$(pt_bash_outside_allow "$(pt_strip_code "$cmd" heredoc)")" && pt_block "$hit"
        fi
      fi
      hit="$(pt_bash_tool_rewrite "$cmd")" && pt_block "$hit"
      hit="$(pt_bash_lead_only "$cmd")" && pt_block_lead "$hit"
      ;;
  esac
  exit 0
}

pt_main
