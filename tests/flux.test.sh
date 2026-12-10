#!/usr/bin/env bash
# Behaviour tests for flux.sh.
#
#   tests/flux.test.sh [SHELL]
#
# SHELL is the interpreter that runs the script under test (default: sh, i.e.
# dash on Debian/Ubuntu; also try bash). Needs git and flux.
#
# Nothing leaves the machine: git's insteadOf sends the script's GitHub URLs to
# throwaway local repos, and kubectl, curl, ssh-keygen and age-keygen are stubs.
# The cluster's Secrets are files in $CLUSTER; opened PRs are lines in $CURL_LOG.
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../flux.sh"
SH="${1:-sh}"

REAL_FLUX="$(command -v flux)" || { echo "flux is required" >&2; exit 2; }
for tool in git "$SH"; do
  command -v "$tool" > /dev/null 2>&1 || { echo "$tool is required" >&2; exit 2; }
done

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export TMPDIR="$WORK/tmp" HOME="$WORK" GITHUB_TOKEN=tok
export CLUSTER="$WORK/cluster" CURL_LOG="$WORK/curl.log" REAL_FLUX KUBECTL_FAIL=""
export GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_GLOBAL="$WORK/gitconfig"
cat > "$GIT_CONFIG_GLOBAL" <<EOF
[user]
  name = test
  email = test@example.com
[init]
  defaultBranch = main
[url "$WORK/git/"]
  insteadOf = https://x-access-token:tok@github.com/martin-nef/
EOF

mkdir "$WORK/tmp" "$WORK/bin"
export PATH="$WORK/bin:$PATH"
cat > "$WORK/bin/flux" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "get sources") ;;                          # already bootstrapped
  "create secret") touch "$CLUSTER/$4" ;;    # flux create secret git <name>
  *) exec "$REAL_FLUX" "$@" ;;
esac
EOF
cat > "$WORK/bin/kubectl" <<'EOF'
#!/usr/bin/env bash
# kubectl -n flux-system get secret <name> [-o jsonpath=...]
# kubectl -n flux-system create secret generic <name> --from-file=age.agekey=/dev/stdin
if [ "$3" = create ]; then cat > "$CLUSTER/$6"; exit; fi
if [ -n "$KUBECTL_FAIL" ] && [[ "$5" == *-sops-age ]]; then echo "$KUBECTL_FAIL" >&2; exit 1; fi
[ -e "$CLUSTER/$5" ] || { echo "Error from server (NotFound): secrets \"$5\" not found" >&2; exit 1; }
[ $# -le 5 ] || base64 < "$CLUSTER/$5" | tr -d '\n'
EOF
cat > "$WORK/bin/curl" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  */pulls*) echo "$*" >> "$CURL_LOG"; echo '{"html_url": "https://github.com/martin-nef/x/pull/7"}' ;;
esac
EOF
cat > "$WORK/bin/ssh-keygen" <<'EOF'
#!/usr/bin/env bash
while [ "$1" != -f ]; do shift; done
echo private > "$2"; echo public > "$2.pub"
EOF
cat > "$WORK/bin/age-keygen" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = -y ]; then sed 's/^SECRET-/age1public/'; else echo "SECRET-$RANDOM"; fi
EOF
chmod +x "$WORK"/bin/*

pass=0
fail=0
OUT=""
RC=0

# check <description> <command...>: ok if the command succeeds.
check() {
  local desc="$1"
  shift
  if "$@" > /dev/null 2>&1; then
    pass=$((pass + 1))
    echo "  ok   $desc"
  else
    fail=$((fail + 1))
    echo "  FAIL $desc"
    printf '%s\n' "$OUT" | head -n 15 | sed 's/^/       | /'
  fi
}

section() {
  echo "== [$SH] $1"
}

not() { ! "$@"; }
passed() { [ "$RC" -eq 0 ]; }
failed() { [ "$RC" -ne 0 ]; }
out_has() { grep -qF -- "$1" <<< "$OUT"; }
prs() { [ "$(grep -c . "$CURL_LOG")" = "$1" ]; }
show() { git -C "$WORK/git/$1.git" show "$2"; }
file_has() { show "$1" "$2" | grep -qF -- "$3"; }
manifest_has() { file_has cluster-infra "$1-flux-bootstrap:nefcloud/apps/$1.yaml" "$2"; }

# commit <repo>: push the files of $WORK/src to main of a new repo.
commit() {
  git init -q --bare "$WORK/git/$1.git"
  (cd "$WORK/src" && git init -q && git add -A && git commit -qm test && git push -q "$WORK/git/$1.git" HEAD:main)
  rm -rf "$WORK/src"
}

# setup <flux-apps line>...: a cluster without secrets, and cluster-infra with
# these apps and none registered. Each app's repo, named as the app, is there.
setup() {
  rm -rf "$WORK/git" "$WORK/src" "$CLUSTER"
  mkdir -p "$WORK/git" "$CLUSTER" "$WORK/src/nefcloud/apps"
  : > "$CURL_LOG"
  KUBECTL_FAIL=""
  printf '%s\n' "$@" > "$WORK/src/flux-apps"
  printf 'resources:\n  - x.yaml\n' > "$WORK/src/nefcloud/apps/kustomization.yaml"
  commit cluster-infra
  local line
  for line in "$@"; do
    mkdir "$WORK/src"
    echo readme > "$WORK/src/README.md"
    commit "${line%% *}"
  done
  mkdir -p "$WORK/src/deploy"
  echo "# keys" > "$WORK/src/deploy/secret-keys.txt"
  commit ops-broker
}

# listed <line>: ops-broker's list of SOPS keys with this line.
listed() {
  rm -rf "$WORK/git/ops-broker.git"
  mkdir -p "$WORK/src/deploy"
  echo "$1" > "$WORK/src/deploy/secret-keys.txt"
  commit ops-broker
}

# key_pr_has <app> <line>: the branch of the app's ops-broker PR lists the line.
key_pr_has() {
  local branch
  branch="$(git -C "$WORK/git/ops-broker.git" for-each-ref --format='%(refname:short)' "refs/heads/sops-key-$1-*")"
  [ -n "$branch" ] && show ops-broker "$branch:deploy/secret-keys.txt" | grep -qxF -- "$2"
}

# registered <app> <text>: merge a manifest holding the text into cluster-infra.
registered() {
  git clone -q "$WORK/git/cluster-infra.git" "$WORK/src"
  (cd "$WORK/src" && echo "$2" > "nefcloud/apps/$1.yaml" && git add -A && git commit -qm test && git push -q origin HEAD:main)
  rm -rf "$WORK/src"
}

# run: the script, over stdin as CI runs it.
run() {
  OUT="$("$SH" -s < "$SCRIPT" 2>&1)"
  RC=$?
}

section "a new app"
setup "# comment" demo
run
check "succeeds" passed
check "opens three PRs: its registration, its .sops.yaml and its key in ops-broker" prs 3
check "ops-broker gets the key" key_pr_has demo "demo $(age-keygen -y < "$CLUSTER/demo-sops-age")"
check "and keeps its list" key_pr_has demo "# keys"
check "the PRs are not drafts" not grep -q draft "$CURL_LOG"
check "gets a deploy key" test -e "$CLUSTER/demo-auth"
check "gets a SOPS key" grep -q SECRET- "$CLUSTER/demo-sops-age"
check "its manifest decrypts with that key" manifest_has demo "name: demo-sops-age"
check "is applied with its own account" manifest_has demo "serviceAccountName: app-demo"
check "the manifest has the account" manifest_has demo "kind: RoleBinding"
check "the manifest has the namespace" manifest_has demo "kind: Namespace"
check ".sops.yaml has the key's public half" file_has demo sops-key:.sops.yaml "age: $(age-keygen -y < "$CLUSTER/demo-sops-age")"
check ".sops.yaml keeps its regexes" file_has demo sops-key:.sops.yaml 'path_regex: .*secrets?.*\.ya?ml$'
check "the private key is in no repo" not grep -qF "$(cat "$CLUSTER/demo-sops-age")" <(git -C "$WORK/git/demo.git" show sops-key) <(git -C "$WORK/git/cluster-infra.git" show demo-flux-bootstrap)
check "nor in the output" not out_has "$(cat "$CLUSTER/demo-sops-age")"

section "a second run changes nothing"
key="$(cat "$CLUSTER/demo-sops-age")"
run
check "succeeds" passed
check "opens no more PRs" prs 3
check "keeps the key" test "$key" = "$(cat "$CLUSTER/demo-sops-age")"

section "a full-account app"
setup "demo - - - full"
run
check "succeeds" passed
check "has no account of its own" not manifest_has demo "serviceAccountName"
check "leaves the namespace to the app" not manifest_has demo "kind: Namespace"
check "still gets a SOPS key" test -e "$CLUSTER/demo-sops-age"

section "apps already registered"
setup demo
registered demo "name: flux-sops-age"
run
check "one on another key succeeds" passed
check "and gets no key" test ! -e "$CLUSTER/demo-sops-age"
check "and no PR" prs 0

setup demo
registered demo "name: demo-sops-age"
mkdir "$WORK/src"
echo mine > "$WORK/src/.sops.yaml"
rm -rf "$WORK/git/demo.git"
commit demo
echo SECRET-mine > "$CLUSTER/demo-sops-age"
listed "demo age1publicmine"
run
check "one with its key and .sops.yaml succeeds" passed
check "keeps its key" grep -qx SECRET-mine "$CLUSTER/demo-sops-age"
check "and gets no PR" prs 0

section "a key ops-broker doesn't list"
listed "demo age1publicold"
run
check "a rotated key succeeds" passed
check "and gets one PR" prs 1
check "with the new key" key_pr_has demo "demo age1publicmine"
check "and the old one" key_pr_has demo "demo age1publicold"
run
check "a second run opens no more" prs 1

setup "demo app"
git clone -q "$WORK/git/demo.git" "$WORK/src" && rm -rf "$WORK/src/.git"
commit app
run
check "an app named unlike its repo succeeds" passed
check "is listed by its repo" key_pr_has demo "app $(age-keygen -y < "$CLUSTER/demo-sops-age")"

setup demo
rm -rf "$WORK/git/ops-broker.git"
mkdir "$WORK/src"
echo readme > "$WORK/src/README.md"
commit ops-broker
run
check "an ops-broker without the list is left alone" prs 2
check "and the run succeeds" passed

section "errors stop the run"
setup demo
export KUBECTL_FAIL="Unable to connect to the server"
run
check "a kubectl error is not taken for a missing key" failed
check "and is shown" out_has "Unable to connect to the server"
check "and no key is made" test ! -e "$CLUSTER/demo-sops-age"

setup "demo - - - admin"
run
check "an unknown account fails" failed
check "and is named" out_has "account must be app or full, not admin"
check "and nothing is opened" prs 0

echo
echo "[$SH] passed=$pass failed=$fail"
[ "$fail" = 0 ]
