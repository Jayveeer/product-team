#!/usr/bin/env bash
# Validate pt-* agent files: frontmatter, tool limits and guard hooks.
#
# Usage: lint-agents.sh <agents-dir>
# Exit:  0 clean; 1 violations (one "file: problem" line each on stdout);
#        2 usage error (no such dir, no *.md files).
#
# Checks, per agent file:
#   - YAML frontmatter present; `name` = file name without .md, starts `pt-`;
#     `description` non-empty; `permissionMode` not used (ignored when the main
#     session is in auto/acceptEdits, so it must not carry safety).
#   - every agent: a `tools:` list with only tools the hooks can watch or that
#     cannot deploy (no `*`, Skill, Agent, Monitor or MCP tools).
#   - every agent: guard-deploy.sh as a PreToolUse hook whose matcher covers Bash.
#   - pt-reviewer, pt-security, pt-release: Edit, Write, MultiEdit, NotebookEdit
#     not available (absent from `tools`, or disallowed when `tools` is absent).
#   - pt-builder, pt-refiner: require-green.sh as a Stop/SubagentStop hook;
#     protect-paths.sh as a PreToolUse hook.
#   - pt-planner: protect-paths.sh with PT_ALLOW_ONLY; pt-qa, pt-tester: protect-paths.sh
#     with PT_ALLOW_ONLY and PT_DENY_READ.
#   - every hooks/<x>.sh a hook command names exists. `$HOME/product-team/`,
#     `${HOME}/product-team/` and `~/product-team/` resolve to this repo (the
#     installed location), other `$HOME`/`~` to $HOME.
#
# Frontmatter is parsed with awk/sed (no yq): flat `key: value` lines, list
# values as `a, b` / `[a, b]` / `- a` lines, and the `hooks:` block in the
# documented shape (event -> - matcher/hooks -> - type/command). bash 3.2 / BSD.

repo="$(cd "$(dirname "$0")/.." && pwd)"
dir="$1"
if [ -z "$dir" ] || [ ! -d "$dir" ]; then
  echo "usage: lint-agents.sh <agents-dir> (no such directory: ${dir:-<none>})" >&2
  exit 2
fi

violations=0
bad() { # file message
  echo "$1: $2"
  violations=$((violations + 1))
}

# Frontmatter lines (between the first two `---` lines); fails if none.
frontmatter() {
  awk 'NR == 1 { if ($0 != "---") exit 1; next }
       $0 == "---" { closed = 1; exit 0 }
       { print }
       END { if (!closed) exit 1 }' "$1"
}

# Value of a top-level scalar key, surrounding quotes removed.
fm_value() { # fm key
  printf '%s\n' "$1" | sed -n "s/^$2:[[:space:]]*//p" | head -n 1 \
    | sed -E "s/[[:space:]]+\$//; s/^\"(.*)\"\$/\\1/; s/^'(.*)'\$/\\1/"
}

# Items of a top-level list key, one per line ("a, b", "[a, b]" or "- a" lines).
fm_list() { # fm key
  printf '%s\n' "$1" | awk -v key="$2" '
    function emit(s,   n, i, parts) {
      gsub(/[\[\]"\047]/, "", s)
      n = split(s, parts, ",")
      for (i = 1; i <= n; i++) { gsub(/^[ \t]+|[ \t]+$/, "", parts[i]); if (parts[i] != "") print parts[i] }
    }
    inlist && /^[ \t]+- / { s = $0; sub(/^[ \t]+- /, "", s); emit(s); next }
    inlist && /^[^ \t]/ { inlist = 0 }
    $0 ~ "^" key ":" { s = $0; sub("^" key ":[ \t]*", "", s); if (s == "") inlist = 1; else emit(s) }'
}

# 0 if the key is present at the top level.
fm_has() { printf '%s\n' "$1" | grep -qE "^$2:"; }

# Hook commands as "event<TAB>matcher<TAB>command" lines (empty matcher -> "*").
fm_hooks() {
  printf '%s\n' "$1" | awk '
    function unq(s) {
      gsub(/^[ \t]+|[ \t]+$/, "", s)
      if (s ~ /^".*"$/ || s ~ /^\047.*\047$/) s = substr(s, 2, length(s) - 2)
      return s
    }
    /^hooks:[ \t]*$/ { inh = 1; evind = -1; next }
    inh && /^[^ \t]/ { inh = 0 }
    !inh || /^[ \t]*$/ || /^[ \t]*#/ { next }
    {
      match($0, /^[ \t]*/); ind = RLENGTH
      line = substr($0, ind + 1)
      if (evind < 0) evind = ind
      if (ind == evind && line ~ /^[A-Za-z]+:[ \t]*$/) { ev = line; sub(/:.*/, "", ev); matcher = ""; next }
      if (line ~ /^- matcher:/) { m = line; sub(/^- matcher:/, "", m); matcher = unq(m); next }
      if (line ~ /^- hooks:/ && ind <= evind + 4) { matcher = ""; next }
      if (line ~ /^(- )?command:/) { c = line; sub(/^(- )?command:/, "", c); printf "%s\t%s\t%s\n", ev, (matcher == "" ? "*" : matcher), unq(c) }
    }'
}

# 0 if a hook matcher (regex) applies to the tool.
matcher_has() { # tool matcher
  case "$2" in "" | "*") return 0 ;; esac
  printf '%s' "$1" | grep -qE "^($2)\$"
}
matcher_has_bash() { matcher_has Bash "$1"; }

# allow_only_globs <hooks> <tool>...: the PT_ALLOW_ONLY globs (one per line) of
# the first PreToolUse protect-paths.sh hook whose matcher covers every tool.
# Exit 1 if there is no such hook.
allow_only_globs() {
  local hooks="$1" ev m c v t ok
  shift
  while IFS="$(printf '\t')" read -r ev m c; do
    [ "$ev" = PreToolUse ] || continue
    case "$c" in *hooks/protect-paths.sh*) ;; *) continue ;; esac
    case "$c" in *PT_ALLOW_ONLY=*) ;; *) continue ;; esac
    ok=1
    for t in "$@"; do matcher_has "$t" "$m" || ok=0; done
    [ "$ok" = 1 ] || continue
    v="${c#*PT_ALLOW_ONLY=}"
    case "$v" in
      \'*) v="${v#\'}"; v="${v%%\'*}" ;;
      \"*) v="${v#\"}"; v="${v%%\"*}" ;;
      *) v="${v%%[[:space:]]*}" ;;
    esac
    printf '%s\n' "$v" | tr ':' '\n' | grep -v '^$'
    return 0
  done <<EOF
$hooks
EOF
  return 1
}

# globs_outside <globs> <allowed-ERE>: globs not matching the ERE, one per line.
globs_outside() { printf '%s\n' "$1" | grep -vE "$2" | grep -v '^$'; }

# has_hook <hooks> <event-regex> <command-substring> [required-substring...]:
# 0 if one hook command for a matching event contains all the substrings.
has_hook() {
  local hooks="$1" evre="$2" want="$3" ev m c s ok
  shift 3
  while IFS="$(printf '\t')" read -r ev m c; do
    printf '%s' "$ev" | grep -qE "^($evre)\$" || continue
    case "$c" in *"$want"*) ;; *) continue ;; esac
    ok=1
    for s in "$@"; do case "$c" in *"$s"*) ;; *) ok=0 ;; esac; done
    [ "$ok" = 1 ] && return 0
  done <<EOF
$hooks
EOF
  return 1
}

# missing_hooks <label> <hooks>: one line per hooks/<x>.sh named but absent.
missing_hooks() {
  local label="$1" p r
  printf '%s\n' "$2" | cut -f3 | grep -oE '[^"'"'"' ]*hooks/[A-Za-z0-9_.-]+\.sh' | sort -u |
    while IFS= read -r p; do
      r="$p"
      case "$r" in
        '$HOME/product-team/'* | '${HOME}/product-team/'* | '~/product-team/'*) r="$repo/${r#*/product-team/}" ;;
        '$HOME/'* | '${HOME}/'* | '~/'*) r="$HOME/${r#*/}" ;;
      esac
      [ -f "$r" ] || echo "$label: hook script not found: $p ($r)"
    done
}

shopt -s nullglob
files=("$dir"/*.md)
shopt -u nullglob
if [ "${#files[@]}" -eq 0 ]; then
  echo "lint-agents: no *.md agent files in $dir" >&2
  exit 2
fi

for f in "${files[@]}"; do
  base="$(basename "$f" .md)"
  label="$(basename "$f")"
  if ! fm="$(frontmatter "$f")"; then
    bad "$label" "no YAML frontmatter (file must start with --- ... ---)"
    continue
  fi

  name="$(fm_value "$fm" name)"
  if [ -z "$name" ]; then
    bad "$label" "missing name"
  elif [ "$name" != "$base" ]; then
    bad "$label" "name '$name' must equal the file name '$base'"
  fi
  case "${name:-$base}" in pt-*) ;; *) bad "$label" "name '${name:-$base}' must start with pt-" ;; esac
  [ -n "$(fm_value "$fm" description)" ] || bad "$label" "missing description"
  fm_has "$fm" permissionMode && bad "$label" "permissionMode must not be used (ignored in auto/acceptEdits); use tools/disallowedTools and hooks"

  hooks="$(fm_hooks "$fm")"
  tools="$(fm_list "$fm" tools)"
  denied="$(fm_list "$fm" disallowedTools)"

  # Fixed tool list: an inherited tool (e.g. a Vercel MCP deploy) has no guard.
  if [ -z "$tools" ]; then
    bad "$label" "no tools: list (the agent would inherit every tool, deploy tools included)"
  else
    while IFS= read -r t; do
      case "$t" in
        Bash | Read | Write | Edit | MultiEdit | NotebookEdit | Grep | Glob | WebSearch | SendMessage) ;;
        *) bad "$label" "tool '$t' is not on the guarded list" ;;
      esac
    done <<EOF
$tools
EOF
  fi

  # guard-deploy on PreToolUse covering Bash
  gd=0
  while IFS="$(printf '\t')" read -r ev m c; do
    [ "$ev" = PreToolUse ] || continue
    case "$c" in *hooks/guard-deploy.sh*) matcher_has_bash "$m" && gd=1 ;; esac
  done <<EOF
$hooks
EOF
  [ "$gd" = 1 ] || bad "$label" "no guard-deploy.sh PreToolUse hook covering Bash"

  case "$name" in
    pt-reviewer | pt-design-reviewer | pt-security | pt-release)
      for t in Edit Write MultiEdit NotebookEdit; do
        if [ -n "$tools" ] || fm_has "$fm" tools; then
          printf '%s\n' "$tools" | grep -qxE "$t|\*" && bad "$label" "$name must not have $t in tools"
        else
          printf '%s\n' "$denied" | grep -qx "$t" || bad "$label" "$name inherits all tools: add $t to disallowedTools (or list tools)"
        fi
      done ;;
  esac
  case "$name" in
    pt-builder | pt-refiner)
      has_hook "$hooks" 'Stop|SubagentStop' hooks/require-green.sh \
        || bad "$label" "$name needs require-green.sh as a Stop hook"
      has_hook "$hooks" PreToolUse hooks/protect-paths.sh \
        || bad "$label" "$name needs protect-paths.sh as a PreToolUse hook" ;;
    pt-planner)
      has_hook "$hooks" PreToolUse hooks/protect-paths.sh PT_ALLOW_ONLY= \
        || bad "$label" "$name needs protect-paths.sh with PT_ALLOW_ONLY" ;;
    pt-qa | pt-tester)
      has_hook "$hooks" PreToolUse hooks/protect-paths.sh PT_ALLOW_ONLY= PT_DENY_READ= \
        || bad "$label" "$name needs protect-paths.sh with PT_ALLOW_ONLY and PT_DENY_READ" ;;
    pt-designer)
      if globs="$(allow_only_globs "$hooks" Write Edit Bash)"; then
        while IFS= read -r g; do
          [ -n "$g" ] && bad "$label" "$name PT_ALLOW_ONLY glob '$g' is not design.md, design-tokens.css or spec.md in .product-team/"
        done <<EOF
$(globs_outside "$globs" '^\.product-team/(design\.md|design-tokens\.css|spec\.md)$')
EOF
      else
        bad "$label" "$name needs protect-paths.sh with PT_ALLOW_ONLY on a matcher covering Write, Edit and Bash"
      fi
      has_hook "$hooks" PreToolUse hooks/protect-paths.sh PT_GIT_DENY= add commit \
        || bad "$label" "$name needs PT_GIT_DENY with add and commit on protect-paths.sh (the lead commits the spec)" ;;
    pt-design-reviewer)
      if globs="$(allow_only_globs "$hooks" Bash)"; then
        while IFS= read -r g; do
          [ -n "$g" ] && bad "$label" "$name PT_ALLOW_ONLY glob '$g' is outside .product-team/design-review/"
        done <<EOF
$(globs_outside "$globs" '^\.product-team/design-review/')
EOF
      else
        bad "$label" "$name needs protect-paths.sh with PT_ALLOW_ONLY covering Bash"
      fi ;;
  esac

  # Referenced hook scripts must exist.
  missing="$(missing_hooks "$label" "$hooks")"
  if [ -n "$missing" ]; then
    printf '%s\n' "$missing"
    violations=$((violations + $(printf '%s\n' "$missing" | wc -l)))
  fi
done

if [ "$violations" -gt 0 ]; then
  echo "lint-agents: $violations violation(s)" >&2
  exit 1
fi
echo "lint-agents: ${#files[@]} agent file(s) ok"
exit 0
