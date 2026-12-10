#!/bin/sh
# Bootstrap Flux and register app repos. Replaces the old ansible flux role.
# Requires: flux, kubectl, curl, ssh-keygen, git, a kubeconfig pointing at the
# cluster, and GITHUB_TOKEN (repo admin scope, used for bootstrap, deploy keys and PRs).
# Each new app gets a branch <name>-flux-bootstrap and a PR into main.
# The deploy key and <name>-auth secret are created once the PR is open, and
# again on any later run where the secret is missing. So is the app's SOPS key,
# the <name>-sops-age secret, with a PR in the app repo adding its public half,
# and one in ops-broker adding it to the keys that repo's secrets may use.
#
# Wrapped in main() so the whole script is parsed before it runs; CI pipes it
# into `ssh ... bash -s`, where commands would otherwise read the rest of the
# script from stdin.
set -eu

main() {
  OWNER=martin-nef

  : "${GITHUB_TOKEN:?GITHUB_TOKEN must be set}"
  export GITHUB_TOKEN

  # On k3s hosts kubectl is the k3s binary, which defaults an unset KUBECONFIG
  # to /etc/rancher/k3s/k3s.yaml (root-only) instead of ~/.kube/config, while
  # flux uses ~/.kube/config. Pin both to the same file; non-interactive ssh
  # sessions don't load the profile that might otherwise set it.
  export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/config}"

  if flux get sources git flux-system -n flux-system >/dev/null 2>&1; then
    echo "Flux already bootstrapped"
  else
    flux bootstrap github \
      --owner="$OWNER" \
      --repository=cluster-infra \
      --branch=main \
      --path=nefcloud \
      --personal
  fi

  WORKDIR="$(mktemp -d)"
  trap 'rm -rf "$WORKDIR"' EXIT INT TERM

  REPO_DIR="$WORKDIR/cluster-infra"
  git clone -q --branch main \
    "https://x-access-token:$GITHUB_TOKEN@github.com/$OWNER/cluster-infra.git" \
    "$REPO_DIR"
  git -C "$REPO_DIR" config user.name "Flux Bot"
  git -C "$REPO_DIR" config user.email "flux@users.noreply.github.com"

  # Read from the clone rather than the local checkout, since CI runs this
  # script remotely. Strips # comments and blank lines.
  APPS="$(sed -e 's/#.*//' -e '/^[[:space:]]*$/d' "$REPO_DIR/flux-apps")"

  echo "$APPS" | while read -r name repo branch path account; do
    [ -n "$name" ] || continue
    [ -n "${repo:-}" ] && [ "$repo" != - ] || repo="$name"
    [ -n "${branch:-}" ] && [ "$branch" != - ] || branch=main
    [ -n "${path:-}" ] && [ "$path" != - ] || path=./deploy
    [ -n "${account:-}" ] && [ "$account" != - ] || account=app
    case "$account" in
      app|full) ;;
      *) echo "$name: account must be app or full, not $account" >&2; exit 1 ;;
    esac

    url="ssh://git@github.com/$OWNER/$repo.git"
    open_pr "$name" "$url" "$branch" "$path" "$account"
    ensure_deploy_key "$name" "$repo" "$url"
    ensure_sops_key "$name" "$repo" "$branch"
  done
}

# Commit the app's Flux manifests to a new branch and open a PR,
# unless they are already on main or the branch has been pushed.
open_pr() {
  name="$1" url="$2" branch="$3" path="$4" account="$5"
  pr_branch="$name-flux-bootstrap"

  if git -C "$REPO_DIR" cat-file -e "origin/main:nefcloud/apps/$name.yaml" 2>/dev/null; then
    echo "$name: manifest exists on main"
    return
  fi
  rc=0
  git -C "$REPO_DIR" ls-remote --exit-code --heads origin "$pr_branch" >/dev/null || rc=$?
  case "$rc" in
    0) echo "$name: branch $pr_branch already pushed"; return ;;
    2) ;;
    *) echo "$name: ls-remote failed ($rc)" >&2; exit 1 ;;
  esac

  wt="$WORKDIR/wt-$name"
  git -C "$REPO_DIR" worktree add -q -B "$pr_branch" "$wt" origin/main
  {
    flux create source git "$name" \
      --url="$url" \
      --branch="$branch" \
      --interval=1m \
      --secret-ref="$name-auth" \
      --export
    set -- --decryption-provider=sops --decryption-secret="$name-sops-age"
    [ "$account" = full ] || set -- "$@" --service-account="app-$name"
    flux create kustomization "$name" \
      --source="GitRepository/$name" \
      --path="$path" \
      --prune=true \
      --interval=10m \
      "$@" \
      --export
    [ "$account" = full ] || app_account "$name"
  } > "$wt/nefcloud/apps/$name.yaml"
  # Assumes resources: is the last key in the file.
  printf '  - %s.yaml\n' "$name" >> "$wt/nefcloud/apps/kustomization.yaml"

  title="chore(flux): register $name"
  git -C "$wt" add "nefcloud/apps/$name.yaml" nefcloud/apps/kustomization.yaml
  git -C "$wt" commit -q -m "$title"
  git -C "$wt" push -q -u origin "$pr_branch"
  git -C "$REPO_DIR" worktree remove "$wt"

  create_pr cluster-infra "$pr_branch" main "$title" \
    "Registers $name with Flux. The deploy key ($name-auth) and the SOPS key ($name-sops-age) are created by flux.sh once this PR is open; check that its run was green before you merge."
}

# Open a PR in a repo: create_pr <repo> <head> <base> <title> <body>
create_pr() {
  pr_url="$(curl -sS --fail --connect-timeout 10 --max-time 30 -X POST \
    -H "Authorization: token $GITHUB_TOKEN" \
    -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/$OWNER/$1/pulls" \
    -d "{\"title\":\"$4\",\"head\":\"$2\",\"base\":\"$3\",\"body\":\"$5\"}" \
    | grep -o '"html_url": *"[^"]*/pull/[0-9]*"' | head -n 1 | sed 's/.*"\(http[^"]*\)"/\1/')"
  [ -n "$pr_url" ] || { echo "$1: failed to open PR for $2" >&2; exit 1; }
  echo "$1: opened PR $pr_url"
}

# The app's namespace, and the account Flux applies the app with: it may only
# change that namespace (role: nefcloud/cluster/flux-app/).
app_account() {
  cat <<EOF
---
apiVersion: v1
kind: Namespace
metadata:
  name: $1
  annotations:
    kustomize.toolkit.fluxcd.io/prune: disabled
  labels:
    pod-security.kubernetes.io/enforce: baseline
    pod-security.kubernetes.io/enforce-version: latest
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: app-$1
  namespace: flux-system
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: flux-app
  namespace: $1
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: flux-app
subjects:
  - kind: ServiceAccount
    name: app-$1
    namespace: flux-system
EOF
}

# Print the ids of the repo's deploy keys titled flux-<name>, one per line.
# Parses with sed/awk since jq is not a requirement.
list_deploy_key_ids() {
  name="$1" repo="$2"
  curl -sS --fail --connect-timeout 10 --max-time 30 \
    -H "Authorization: token $GITHUB_TOKEN" \
    -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/$OWNER/$repo/keys?per_page=100" \
    | grep -oE '"(id|title)": *("[^"]*"|[0-9]+)' \
    | sed -E 's/^"id": *([0-9]+)$/id \1/; s/^"title": *"(.*)"$/title \1/' \
    | awk -v t="flux-$name" '$1 == "id" { id = $2 } $1 == "title" && $2 == t { print id }'
}

# Generate a deploy key, register it on the app repo and store it as the
# <name>-auth secret, unless that secret already exists. A key left on the
# repo by an earlier run that died before the secret was created is useless
# (the private half is gone), so it is deleted and replaced.
ensure_deploy_key() {
  name="$1" repo="$2" url="$3"

  # Only a genuine NotFound means the secret is missing. Any other failure
  # (no kubeconfig, RBAC, API down) must not look like "missing", or every run
  # would register another deploy key and overwrite the secret.
  if out="$(kubectl -n flux-system get secret "$name-auth" 2>&1)"; then
    return
  fi
  case "$out" in
    *NotFound*|*"not found"*) ;;
    *) echo "$name: cannot check secret $name-auth: $out" >&2; exit 1 ;;
  esac

  for key_id in $(list_deploy_key_ids "$name" "$repo"); do
    curl -sS --fail --connect-timeout 10 --max-time 30 -X DELETE \
      -H "Authorization: token $GITHUB_TOKEN" \
      -H "Accept: application/vnd.github+json" \
      "https://api.github.com/repos/$OWNER/$repo/keys/$key_id" >/dev/null
    echo "$name: removed stale deploy key flux-$name ($key_id)"
  done

  keyfile="$WORKDIR/$name-id_ed25519"
  rm -f "$keyfile" "$keyfile.pub"
  ssh-keygen -t ed25519 -f "$keyfile" -N "" -C "flux-$name" -q

  curl -sS --fail --connect-timeout 10 --max-time 30 -X POST \
    -H "Authorization: token $GITHUB_TOKEN" \
    -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/$OWNER/$repo/keys" \
    -d "{\"title\":\"flux-$name\",\"key\":\"$(cat "$keyfile.pub")\",\"read_only\":true}" \
    >/dev/null
  echo "$name: registered deploy key flux-$name"

  flux create secret git "$name-auth" --url="$url" --private-key-file="$keyfile"
  rm -f "$keyfile" "$keyfile.pub"
}

# Generate the app's SOPS key as the <name>-sops-age secret, unless it exists,
# and open a PR in the app repo whose .sops.yaml has its public half. Only for
# an app whose manifest decrypts with that secret.
ensure_sops_key() {
  name="$1" repo="$2" branch="$3" secret="$1-sops-age"

  if ! git -C "$REPO_DIR" show "origin/main:nefcloud/apps/$name.yaml" 2>/dev/null | grep -q "name: $secret$" &&
     ! git -C "$REPO_DIR" show "origin/$name-flux-bootstrap:nefcloud/apps/$name.yaml" 2>/dev/null | grep -q "name: $secret$"; then
    return
  fi

  # As for the deploy key: only a genuine NotFound may look like "missing".
  if ! out="$(kubectl -n flux-system get secret "$secret" 2>&1)"; then
    case "$out" in
      *NotFound*|*"not found"*) ;;
      *) echo "$name: cannot check secret $secret: $out" >&2; exit 1 ;;
    esac
    get_age_keygen
    key="$("$AGE_KEYGEN" 2>/dev/null)"
    printf '%s\n' "$key" | kubectl -n flux-system create secret generic "$secret" --from-file=age.agekey=/dev/stdin
    echo "$name: created SOPS key $secret"
  fi

  get_age_keygen
  public="$(kubectl -n flux-system get secret "$secret" -o jsonpath='{.data.age\.agekey}' | base64 -d | "$AGE_KEYGEN" -y)"
  [ -n "$public" ] || { echo "$name: cannot read the public key of $secret" >&2; exit 1; }
  list_sops_key "$name" "$repo" "$public"

  app_dir="$WORKDIR/app-$name"
  git clone -q --depth 1 --branch "$branch" "https://x-access-token:$GITHUB_TOKEN@github.com/$OWNER/$repo.git" "$app_dir"
  if [ -e "$app_dir/.sops.yaml" ] || [ -n "$(git -C "$app_dir" ls-remote --heads origin sops-key)" ]; then
    return
  fi
  cat > "$app_dir/.sops.yaml" <<EOF
# The private half is only in flux-system/$secret, where Flux decrypts with it.
creation_rules:
  - path_regex: .*secrets?.*\.ya?ml\$
    encrypted_regex: ^(data|stringData)\$
    age: $public
EOF
  git -C "$app_dir" switch -q -c sops-key
  git -C "$app_dir" add .sops.yaml
  git -C "$app_dir" -c user.name="Flux Bot" -c user.email="flux@users.noreply.github.com" commit -q -m "chore: add the SOPS public key"
  git -C "$app_dir" push -q -u origin sops-key
  create_pr "$repo" sops-key "$branch" "chore: add the SOPS public key" \
    "Encrypt this app's secrets with this key (sops deploy/secrets.yaml). Flux decrypts them with $secret. Generated by cluster-infra flux.sh."
}

# Open a PR that adds the key to ops-broker's list of the keys it may encrypt
# each repo's secrets to, unless it is there or its branch has been pushed.
list_sops_key() {
  name="$1" repo="$2" public="$3"
  broker_dir="$WORKDIR/ops-broker" list=deploy/secret-keys.txt
  # The key is in the branch's name, so a rotated one gets its own PR.
  key_branch="sops-key-$name-$(printf %s "$public" | cut -c5-12)"

  [ -d "$broker_dir" ] ||
    git clone -q --branch main "https://x-access-token:$GITHUB_TOKEN@github.com/$OWNER/ops-broker.git" "$broker_dir"
  git -C "$broker_dir" cat-file -e "origin/main:$list" 2>/dev/null || return 0 # an ops-broker without the list
  if git -C "$broker_dir" show "origin/main:$list" | grep -qxF "$repo $public" ||
     [ -n "$(git -C "$broker_dir" ls-remote --heads origin "$key_branch")" ]; then
    return
  fi
  git -C "$broker_dir" switch -q -c "$key_branch" origin/main
  echo "$repo $public" >> "$broker_dir/$list"
  git -C "$broker_dir" -c user.name="Flux Bot" -c user.email="flux@users.noreply.github.com" commit -q -m "secret-keys: add the SOPS key of $repo" "$list"
  git -C "$broker_dir" push -q -u origin "$key_branch"
  create_pr ops-broker "$key_branch" main "secret-keys: add the SOPS key of $repo" \
    "Lets github-commit-secret encrypt the secrets of $repo to this key. It is the public half of flux-system/$name-sops-age in the cluster. If $repo has another line, its key was rotated: remove the old line once nothing uses it. Generated by cluster-infra flux.sh."
}

# Set AGE_KEYGEN: the installed age-keygen, or a pinned download.
get_age_keygen() {
  [ -z "${AGE_KEYGEN:-}" ] || return 0
  if AGE_KEYGEN="$(command -v age-keygen)"; then return; fi
  tgz="$WORKDIR/age.tar.gz"
  curl -sSfL --connect-timeout 10 --max-time 60 -o "$tgz" \
    https://github.com/FiloSottile/age/releases/download/v1.3.1/age-v1.3.1-linux-amd64.tar.gz
  echo "bdc69c09cbdd6cf8b1f333d372a1f58247b3a33146406333e30c0f26e8f51377  $tgz" | sha256sum -c --quiet -
  tar -xzf "$tgz" -C "$WORKDIR" age/age-keygen
  AGE_KEYGEN="$WORKDIR/age/age-keygen"
}

main "$@"
