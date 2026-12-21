#!/usr/bin/env bash
# Tests hooks/guard-deploy.sh (PreToolUse(Bash) production-deploy guard).
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/lib.sh"
hook="$here/../hooks/guard-deploy.sh"
MSG="pt: production deploy is done by the lead after the user's OK"

tmp="$(mktmp_space)"
trap 'rm -rf "$tmp"' EXIT

# Fixture repos (path contains a space): one on main, one on pt/x, one on
# pt/up whose upstream is origin/main.
mkrepo() { # dir branch
  mkdir -p "$1"
  git -C "$1" init -q -b "$2" 2>/dev/null
  git -C "$1" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
}
onmain="$tmp/Client Sites/on main"
onpt="$tmp/Client Sites/on pt"
upmain="$tmp/Client Sites/up main"
mkrepo "$onmain" main
mkrepo "$onpt" pt/x
mkrepo "$upmain" main
git -C "$upmain" update-ref refs/remotes/origin/main HEAD
git -C "$upmain" checkout -q -b pt/up
git -C "$upmain" config branch.pt/up.remote origin
git -C "$upmain" config branch.pt/up.merge refs/heads/main

# run <cwd> <command>: sets RC and ERR
run() {
  local json
  json="$(jq -n --arg c "$2" --arg d "$1" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}')"
  ERR="$(printf '%s' "$json" | /bin/bash "$hook" 2>&1 >/dev/null)"
  RC=$?
}

blocked() { # command [cwd]
  run "${2:-$onpt}" "$1"
  assert_eq 2 "$RC" "blocked: $1"
  case "$ERR" in *"$MSG"*) ;; *) echo "  FAIL message for: $1 got [$ERR]"; PT_FAILS=$((PT_FAILS + 1)) ;; esac
}
allowed() { # command [cwd]
  run "${2:-$onpt}" "$1"
  assert_eq 0 "$RC" "allowed: $1"
}

echo "-- blocked forms"
blocked 'vercel --prod'
blocked 'vercel deploy --prod'
blocked 'vercel --prod --yes'
blocked 'cd x && vercel --prod'
blocked 'npx vercel --prod'
blocked 'npx -y vercel@latest deploy --prod'
blocked 'FOO=1 vercel --prod'
blocked 'vercel   --prod'
blocked '/usr/local/bin/vercel --prod'
blocked 'vercel --target production'
blocked 'vercel --target=production'
blocked 'bash -c "vercel --prod"'
blocked 'echo hi; vercel --prod'
blocked 'false || vercel --prod'
blocked 'eval "vercel --prod"'
blocked 'echo $(vercel --prod)'
blocked 'netlify deploy --prod'
blocked 'netlify deploy -p'
blocked 'npx netlify-cli deploy --prod'
blocked 'firebase deploy'
blocked 'firebase deploy --only hosting'
blocked 'wrangler deploy'
blocked 'npx wrangler deploy --env production'
blocked 'wrangler pages deploy dist'
blocked 'render deploy'
blocked 'gh pr merge 12 --squash'
blocked 'gh  pr  merge'
blocked 'curl -X POST "https://api.render.com/deploy/srv-xxx?key=abc"'
blocked 'wget -qO- https://api.render.com/deploy/srv-xxx?key=abc'
echo "-- git push"
blocked 'git push origin main'
blocked 'git push origin master'
blocked 'git push origin HEAD:main'
blocked 'git push origin pt/x:main'
blocked 'git push --force origin main'
blocked 'git push -f origin main'
blocked 'git push origin +main'
blocked 'git push origin +pt/x:main'
blocked 'git push origin HEAD:refs/heads/main'
blocked 'git push -u origin main'
blocked 'git push --all'
blocked 'git -C dir push origin main'
blocked '/usr/bin/git push origin main'
blocked 'git   push   origin   main'
blocked "bash -c 'git push origin main'"
blocked 'cd sub && git push origin main'
blocked 'git push' "$onmain"
blocked 'git push origin' "$onmain"
blocked 'git push origin HEAD' "$onmain"
blocked 'git -C "'"$onmain"'" push' "$onpt"
blocked 'git push' "$upmain"
echo "-- allowed forms"
allowed 'vercel'
allowed 'vercel deploy'
allowed 'git push -u origin pt/booking'
allowed 'git push origin pt/x:pt/y'
allowed 'git push' "$onpt"
allowed 'git push origin HEAD' "$onpt"
allowed 'git status'
allowed 'git log main'
allowed 'git diff main..HEAD'
allowed 'npm run build'
allowed 'wrangler deploy --env preview'
allowed 'wrangler dev'
allowed 'netlify deploy'
allowed 'gh pr view 3'
allowed 'curl https://example.com'

echo "-- review bypasses"
blocked "git push origin \\
main"
blocked "vercel deploy \\
  --prod"
blocked 'git push origin main>/dev/null'
blocked 'vercel --prod>out.txt'
blocked 'git push origin @' "$onmain"
blocked 'git push origin HEAD:heads/main'
blocked 'gh api repos/o/r/merges -f base=main'
blocked "gh api graphql -f query='mutation{mergePullRequest(input:{pullRequestId:1}){clientMutationId}}'"
blocked 'gh api -X PATCH repos/o/r/git/refs/heads/main'
blocked 'curl -X PUT https://api.github.com/repos/o/r/pulls/3/merge'
blocked 'curl -X PATCH https://api.github.com/repos/o/r/git/refs/heads/main'
blocked 'curl -X POST https://API.RENDER.COM/deploy/srv-xxx?key=abc'
blocked "curl -X POST 'https://api.render.com''/deploy/srv-xxx'"
blocked 'npx firebase-tools deploy'
blocked 'ntl deploy --prod'
blocked 'vercel alias set my-deploy.vercel.app example.com'
blocked 'npx gh-pages -d dist'
blocked "curl -X POST https://api.render.com/de\\
ploy/x"
blocked "curl -X PUT https://api.github.com/repos/o/r/pulls/3/mer\\
ge"
allowed 'git push origin @' "$onpt"
echo "-- non-Bash and bad input"
out="$(printf '%s' '{"tool_name":"Edit","tool_input":{"file_path":"/x"},"cwd":"/"}' | /bin/bash "$hook" 2>&1)"
assert_eq 0 "$?" "non-Bash tool allowed"
out="$(printf '%s' 'not json' | /bin/bash "$hook" 2>&1)"
assert_eq 2 "$?" "bad JSON fails closed"

echo "-- other hosts and deploy scripts (final review)"
for c in 'npm run deploy' 'pnpm deploy' 'yarn deploy:prod' 'bun run site:deploy' 'npm publish' 'CI=1 npm run -s deploy' \
  'fly deploy' 'flyctl deploy --now' 'surge dist example.com' 'npx surge dist' 'railway up' 'aws s3 sync dist s3://site' \
  'rsync -az dist/ me@host:/var/www' 'scp -r dist me@host:/var/www' 'git push heroku pt/x' 'git push production pt/x' \
  'vercel redeploy abc' 'gh workflow run deploy.yml' 'npx sst deploy' 'bash -c "npm run deploy"' 'cd x && fly deploy'; do
  blocked "$c"
done
for c in 'npm test' 'npm run deploy:preview' 'npm run build && npm start' 'git commit -m "handle a surge in bookings, deploy notes"' \
  'rsync -a public/ dist/' 'npm i -D vitest' 'grep -rn deploy README.md' 'npx playwright test' 'git commit -m "add npm publish note"'; do
  allowed "$c"
done

finish_tests
