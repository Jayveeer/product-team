#!/usr/bin/env bash
# PreToolUse(Bash) hook: block production deploy commands.
#
# Input: Claude Code PreToolUse JSON on stdin
#   {"tool_name":"Bash","tool_input":{"command":...},"cwd":...}
# Exit:  2 + stderr message when a production deploy is detected; 0 otherwise
#        (non-Bash tools always 0; unreadable input blocks, fail closed).
#
# Token heuristic, not a shell parser: quotes and backslashes are dropped, the
# command is split on shell separators (; | & ( ) ` newline) into segments, and
# a deploy tool word (vercel, git, ...) is looked for ANYWHERE in a segment, so
# `FOO=1 cmd`, `npx vercel`, `bash -c '...'`, `$(...)`, `eval`, `sudo`,
# /usr/bin/git and extra spaces all behave the same. False positives are
# accepted; false negatives are not.
#
# bash 3.2 / BSD userland compatible (macOS).

gd_block() {
  echo "pt: production deploy is done by the lead after the user's OK" >&2
  [ -n "$1" ] && echo "pt: blocked: $1" >&2
  exit 2
}

# Normalised words, one per line; segment boundaries become a lone ";".
gd_words() {
  local c="$1" bsnl=$'\\\n'
  c="${c//"$bsnl"/}" # join backslash-newline continuations
  printf '%s' "$c" | tr -d '"\047\\' | tr '\n' ';' \
    | sed -E 's/(\|\||&&|[;|&()`<>])/ ; /g' | tr ' \t' '\n\n' | grep -v '^$'
}

# Directory after `cd $2` from $1 (lexical; tracks `cd x && git push`).
gd_cd() {
  case "$2" in
    "" | -) printf '%s' "$1" ;;
    /*) printf '%s' "$2" ;;
    "~" | "~/"*) printf '%s' "$HOME${2#\~}" ;;
    *) printf '%s/%s' "$1" "$2" ;;
  esac
}

gd_is_protected_branch() { # main/master, also in refs/heads/ form
  local b="${1#refs/heads/}"
  [ "$b" = main ] || [ "$b" = master ]
}

# gd_push_check <dir> <args after `git push`...>: blocks (exits) on pushes to
# main/master, explicit or implied.
gd_push_check() {
  local dir="$1" a skip=0 spec dst cur up pos=0 i
  shift
  local specs=()
  for a in "$@"; do
    if [ "$skip" = 1 ]; then skip=0; continue; fi
    case "$a" in
      --all | --mirror) gd_block "git push $a" ;;
      -o | --push-option | --repo | --receive-pack | --exec) skip=1 ;;
      -*) ;;
      *) specs+=("$a"); pos=$((pos + 1)) ;;
    esac
  done
  cur="$(git -C "$dir" branch --show-current 2>/dev/null)"
  # specs[0] is the remote; the rest are refspecs.
  a="$(printf '%s' "${specs[0]:-}" | tr '[:upper:]' '[:lower:]')"
  case "$a" in
    *heroku* | *dokku* | prod | prod[-_]* | production* | live | live[-_]* | deploy*) gd_block "git push ${specs[0]}" ;;
  esac
  i=1
  while [ "$i" -lt "$pos" ]; do
    spec="${specs[$i]#+}"
    dst="${spec##*:}"
    dst="${dst#+}"
    gd_is_protected_branch "${dst##*/}" && gd_block "git push ... ${specs[$i]}"
    if { [ "$dst" = HEAD ] || [ "$dst" = @ ]; } && gd_is_protected_branch "$cur"; then
      gd_block "git push ... HEAD while on $cur"
    fi
    i=$((i + 1))
  done
  # No refspec: pushes the current branch (or its upstream).
  if [ "$pos" -le 1 ]; then
    # Branch unknown (not a repo, detached HEAD, unresolved -C path): fail closed.
    [ -n "$cur" ] || gd_block "git push with no refspec and no current branch in $dir"
    gd_is_protected_branch "$cur" && gd_block "git push while on $cur"
    up="$(git -C "$dir" config "branch.$cur.merge" 2>/dev/null)"
    gd_is_protected_branch "$up" && gd_block "git push (upstream $up)"
    up="$(git -C "$dir" rev-parse --abbrev-ref '@{upstream}' 2>/dev/null)"
    case "$up" in */main | */master | main | master) gd_block "git push (upstream $up)" ;; esac
  fi
}

# gd_cmd_pos <i> <words...>: 0 if word i can be the command itself: first in the
# segment, or preceded only by VAR=x, options and wrappers (npx, sudo, bash -c).
gd_cmd_pos() {
  local i="$1" k w
  shift
  local V=("$@")
  for ((k = 0; k < i; k++)); do
    w="${V[$k]##*/}"
    case "$w" in
      *=* | -* | npx | bunx | pnpx | dlx | exec | x | pnpm | yarn | bun | npm | sudo | env | command | nohup | time | nice | xargs | eval | \
        bash | sh | zsh | dash | then | do | else | if | "!" | "{") ;;
      *) return 1 ;;
    esac
  done
  return 0
}

# gd_check_segment <dir> <words...>
gd_check_segment() {
  local dir="$1" i n w name j k sub a env_ok gdir
  shift
  local W=("$@")
  n=${#W[@]}
  for ((i = 0; i < n; i++)); do
    w="${W[$i]}"
    name="${w##*/}"
    case "$w" in @*) name="$w" ;; *) name="${name%%@*}" ;; esac
    # Deploy tools whose names are also ordinary words, or whose every use is a
    # deploy, count only where a command can start.
    if gd_cmd_pos "$i" "${W[@]}"; then
      case "$name" in
        surge | ssh | scp | sftp | lftp | ftp) gd_block "$name" ;;
        rsync | rclone)
          for ((j = i + 1; j < n; j++)); do
            case "${W[$j]}" in -*) ;; *:*) gd_block "$name ${W[$j]}" ;; esac
          done ;;
        fly | flyctl | railway | serverless | sls | cdk | sst | amplify | eb | gcloud | az | dokku | kamal | cap | \
          ansible-playbook)
          for ((j = i + 1; j < n; j++)); do
            case "${W[$j]}" in deploy | up | publish | redeploy | launch | release | production) gd_block "$name ${W[$j]}" ;; esac
          done
          [ "$name" = ansible-playbook ] && gd_block "$name" ;;
        aws | gsutil)
          for ((j = i + 1; j < n; j++)); do
            case "${W[$j]}" in
              sync | rsync | cp | mv | rm | deploy | put-object | create-deployment | start-deployment | update-function-code | update-service)
                gd_block "$name ${W[$j]}" ;;
            esac
          done ;;
        heroku)
          for ((j = i + 1; j < n; j++)); do
            case "${W[$j]}" in container:release | releases:* | pipelines:promote | builds:create) gd_block "heroku ${W[$j]}" ;; esac
          done ;;
        npm | pnpm | yarn | bun)
          for ((j = i + 1; j < n; j++)); do
            a="${W[$j]}"
            case "$a" in
              -m | --message) break ;;
              *preview* | *staging* | *dry-run*) ;;
              deploy | deploy[:_-]* | *[:_-]deploy | *[:_-]deploy[:_-]* | publish | publish[:_-]* | release | release[:_-]*)
                gd_block "$name $a" ;;
            esac
          done ;;
      esac
    fi
    case "$name" in
      vercel | vc)
        for ((j = i + 1; j < n; j++)); do
          a="${W[$j]}"
          case "$a" in
            --prod | --prod=* | --production | --production=* | --target=production | promote | rollback | alias | redeploy)
              gd_block "vercel $a" ;;
            --target) [ "${W[$((j + 1))]:-}" = production ] && gd_block "vercel --target production" ;;
          esac
        done ;;
      netlify | netlify-cli | ntl)
        for ((j = i + 1; j < n; j++)); do
          a="${W[$j]}"
          case "$a" in
            --prod | --prod=* | --prod-if-unlocked | --production | -p) gd_block "netlify $a" ;;
          esac
        done ;;
      git)
        # Skip global options to find the subcommand; honour -C.
        j=$((i + 1)); sub=""; gdir="$dir"
        while [ "$j" -lt "$n" ]; do
          a="${W[$j]}"
          case "$a" in
            -C) gdir="$(gd_cd "$gdir" "${W[$((j + 1))]:-}")"; j=$((j + 2)) ;;
            -c | --git-dir | --work-tree | --namespace | --exec-path) j=$((j + 2)) ;;
            -*) j=$((j + 1)) ;;
            *) sub="$a"; break ;;
          esac
        done
        # A quoted -C path containing spaces is split into several words, so
        # also accept `push` anywhere later in the segment when -C was used.
        if [ "$sub" != push ] && [ "$gdir" != "$dir" ]; then
          for ((k = i + 1; k < n; k++)); do
            [ "${W[$k]}" = push ] && { sub=push; j=$k; break; }
          done
        fi
        if [ "$sub" = push ]; then
          local rest=()
          for ((k = j + 1; k < n; k++)); do rest+=("${W[$k]}"); done
          gd_push_check "$gdir" ${rest[@]+"${rest[@]}"}
        fi ;;
      gh)
        for ((j = i + 1; j < n; j++)); do
          if [ "${W[$j]}" = api ]; then
            for ((k = j + 1; k < n; k++)); do
              a="$(printf '%s' "${W[$k]}" | tr '[:upper:]' '[:lower:]')"
              case "$a" in *merge* | *refs/heads/main* | *refs/heads/master*) gd_block "gh api $a" ;; esac
            done
          fi
          case "${W[$j]}" in
            pr | api)
              for ((k = j + 1; k < n; k++)); do
                case "${W[$k]}" in merge | */merge | */merge\?*) gd_block "gh ${W[$j]} ${W[$k]}" ;; esac
              done ;;
            workflow | release)
              case "${W[$((j + 1))]:-}" in run | create) gd_block "gh ${W[$j]} ${W[$((j + 1))]}" ;; esac ;;
          esac
        done ;;
      gh-pages) gd_block "gh-pages" ;;
      render)
        for ((j = i + 1; j < n; j++)); do
          case "${W[$j]}" in deploy | deploys) gd_block "render ${W[$j]}" ;; esac
        done ;;
      firebase | firebase-tools)
        for ((j = i + 1; j < n; j++)); do
          [ "${W[$j]}" = deploy ] && gd_block "firebase deploy"
        done ;;
      wrangler)
        env_ok=0
        for ((j = i + 1; j < n; j++)); do
          case "${W[$j]}" in
            --env=preview | -e=preview) env_ok=1 ;;
            --env | -e) [ "${W[$((j + 1))]:-}" = preview ] && env_ok=1 ;;
          esac
        done
        for ((j = i + 1; j < n; j++)); do
          case "${W[$j]}" in
            deploy | publish) [ "$env_ok" = 1 ] || gd_block "wrangler ${W[$j]}" ;;
          esac
        done ;;
    esac
  done
}

gd_main() {
  local input tool cmd cwd w dir
  local seg=()
  input="$(cat)"
  tool="$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null)"
  if [ -z "$tool" ]; then
    echo "pt: could not read hook input; blocking to be safe" >&2
    exit 2
  fi
  [ "$tool" = Bash ] || exit 0
  cmd="$(printf '%s' "$input" | jq -r '.tool_input.command // empty')"
  [ -n "$cmd" ] || exit 0
  cwd="$(printf '%s' "$input" | jq -r '.cwd // empty')"
  [ -n "$cwd" ] || cwd="$PWD"

  # Deploy-hook / GitHub API URLs, wherever they appear (lower-cased, quotes removed).
  local flat
  local bsnl=$'\\\n'
  flat="$(printf '%s' "${cmd//"$bsnl"/}" | tr -d '"\047\\' | tr '[:upper:]' '[:lower:]')"
  case "$flat" in
    *api.render.com/deploy* | *api.vercel.com/v1/integrations/deploy* | *api.netlify.com/build_hooks* | *api.vercel.com/*deployments*)
      gd_block "deploy hook URL" ;;
    *api.github.com*merge* | *api.github.com*refs/heads/main* | *api.github.com*refs/heads/master*)
      gd_block "GitHub API merge/ref update" ;;
  esac

  dir="$cwd"
  set -f
  while IFS= read -r w; do
    if [ "$w" = ";" ]; then
      if [ "${#seg[@]}" -gt 0 ]; then
        gd_check_segment "$dir" "${seg[@]}"
        # Track `cd X` so a following `git push` is checked in X.
        if [ "${seg[0]}" = cd ] && [ -n "${seg[1]:-}" ]; then dir="$(gd_cd "$dir" "${seg[1]}")"; fi
      fi
      seg=()
    else
      seg+=("$w")
    fi
  done <<EOF
$(gd_words "$cmd")
EOF
  if [ "${#seg[@]}" -gt 0 ]; then gd_check_segment "$dir" "${seg[@]}"; fi
  set +f
  exit 0
}

gd_main
