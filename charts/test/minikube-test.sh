#!/usr/bin/env bash
#
# Checks what scripts/deploy-minikube.sh does, without a Minikube. The script deletes every BridgeLink
# install in one namespace before it makes a new one, so what matters most is which cluster its
# commands go to. It runs here against stand-ins for minikube, kubectl and helm that only record how
# they were called. This checks that:
#   - every kubectl and helm command names Minikube's own context, whatever kubectl points at, and so
#     do the commands the script prints for the user to run;
#   - when kubectl has no such context, or kubectl is not installed, the script stops and nothing is
#     applied, deleted, installed or uninstalled;
#   - the script gives helm the repo's minikube-values.yaml, and stops before it deletes anything when
#     that file is missing;
#   - that file is the only copy of the Minikube values in the repo.
#
# Lives under charts/ rather than test/ on purpose: build-images.yml runs the full multi-arch image
# build for any change under test/**.
#
# Needs no cluster and no Docker. Run from anywhere in the checkout:
#   bash charts/test/minikube-test.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
WORK="$(mktemp -d)"
# Not "minikube": a user may run Minikube under any profile name, and that name is the context's.
PROFILE="bl-test-profile"
# Real Minikube prints "* " before the profile name when its output is not a color terminal, as in the
# script. With MINIKUBE_IN_STYLE=true, or in Windows Terminal, it prints the name alone.
PROFILE_MARK="* "
PASS=0 FAIL=0

# ---- helpers ----------------------------------------------------------------------------------
ok()   { echo "  PASS: $1"; PASS=$((PASS+1)); }
bad()  { echo "  FAIL: $1"; FAIL=$((FAIL+1)); }
info() { echo "== $1"; }
trap 'rm -rf "${WORK:?}"' EXIT

# ---- stand-ins ---------------------------------------------------------------------------------
# Each records its own name and arguments, one call per line. PATH holds only these and links to the
# ordinary commands the script uses, so no real kubectl, helm or minikube can be reached.
BIN="$WORK/bin"
mkdir -p "$BIN"
for tool in bash env dirname date grep cut cat tr sed awk head tail mktemp rm uuidgen; do
  path="$(command -v "$tool" || true)"
  [ -z "$path" ] || ln -s "$path" "$BIN/$tool"
done

cat > "$BIN/minikube" <<'STUB'
#!/usr/bin/env bash
echo "minikube $*" >> "$CALLS"
case "$*" in
  profile*)       echo "$PROFILE_MARK$PROFILE" ;;
  status*)        echo "host: Running" ;;
  "addons list"*) echo "| metallb | $PROFILE | enabled |"; echo "| ingress | $PROFILE | enabled |" ;;
  ip*)            echo "192.0.2.10" ;;
esac
STUB

cat > "$BIN/kubectl" <<'STUB'
#!/usr/bin/env bash
echo "kubectl $*" >> "$CALLS"
case "$* " in
  "config "*)            # asked whether a context exists
    # Like the real one, it knows a context only by its exact name.
    [ "$CONTEXT_EXISTS" = 1 ] && [ "${*: -1}" = "$PROFILE" ] || { echo "error: context not found" >&2; exit 1; }
    echo "$PROFILE" ;;
  *" -f - "*)            cat > /dev/null ;;
  *" --dry-run=client "*) echo "kind: Namespace" ;;
  *"jsonpath"*)          printf '%s' "$EXTERNAL_IP_STUB" ;;
  *" -o name "*)         echo "secret/left-from-before" ;;
esac
STUB

cat > "$BIN/helm" <<'STUB'
#!/usr/bin/env bash
echo "helm $*" >> "$CALLS"
case " $* " in *" list "*) echo "release-from-before" ;; esac
STUB

# The script waits for a real cluster between steps; there is none here.
printf '#!/usr/bin/env bash\n' > "$BIN/sleep"
chmod +x "$BIN/minikube" "$BIN/kubectl" "$BIN/helm" "$BIN/sleep"

# deploy <case> [context exists: 1 or 0] [external address] : runs the script from a copy of the
# files it uses, so it cannot write to this checkout. Leaves $OUT, $CALLS and $CODE.
deploy() {
  local name="$1" exists="${2:-1}" address="${3-192.0.2.200}"
  TREE="$WORK/$name" OUT="$WORK/$name.out" CALLS="$WORK/$name.calls" CODE=0
  if [ ! -d "$TREE" ]; then new_tree "$name"; fi
  : > "$CALLS"
  env -i HOME="$WORK" PATH="${STUB_PATH:-$BIN}" CALLS="$CALLS" PROFILE="$PROFILE" PROFILE_MARK="$PROFILE_MARK" \
    CONTEXT_EXISTS="$exists" EXTERNAL_IP_STUB="$address" "$BIN/bash" "$TREE/scripts/deploy-minikube.sh" > "$OUT" 2>&1 < /dev/null || CODE=$?
}
new_tree() {
  mkdir -p "$WORK/$1/scripts" "$WORK/$1/charts"
  cp "$REPO_ROOT/scripts/deploy-minikube.sh" "$WORK/$1/scripts/"
  cp "$REPO_ROOT/minikube-values.yaml" "$WORK/$1/"
}

# The calls that change a cluster.
changes() { grep -E '^(kubectl .*\b(apply|create|delete|patch|replace|scale)\b|helm .*\b(install|upgrade|uninstall|delete)\b)' "$CALLS" || true; }

# ---- which cluster ----------------------------------------------------------------------------
# reached_minikube <case> : the last deploy ran to its end and named the Minikube context in every call
reached_minikube() {
  local unnamed
  if [ "$CODE" = 0 ] && grep -q '^helm .*\bupgrade\b' "$CALLS" && grep -q '^helm .*\buninstall\b' "$CALLS" \
      && grep -q '^kubectl .*\bdelete\b.*secret/left-from-before' "$CALLS"; then
    ok "$1: the script ran to its end, and its clean-up and install reached the stand-ins"
  else
    bad "$1: the script did not run to its end (exit $CODE), so the next check proves little: $(tail -n 3 "$OUT")"
  fi
  # `kubectl config` reads kubectl's own file and reaches no cluster.
  unnamed="$(grep '^kubectl ' "$CALLS" | grep -v '^kubectl config ' | grep -vE -- "--context[= ]$PROFILE( |\$)" || true)
$(grep '^helm ' "$CALLS" | grep -vE -- "--kube-context[= ]$PROFILE( |\$)" || true)"
  unnamed="$(printf '%s\n' "$unnamed" | sed '/^$/d')"
  if [ -z "$unnamed" ]; then
    ok "$1: all $(grep -cE '^(kubectl|helm) ' "$CALLS") kubectl and helm calls name the Minikube context"
  else
    bad "$1: $(printf '%s\n' "$unnamed" | wc -l | tr -d ' ') calls go to whatever cluster kubectl points at, among them:"
    printf '%s\n' "$unnamed" | grep -E 'delete|uninstall|upgrade' | head -5 | sed 's/^/      /'
  fi
}

info "Every command goes to Minikube's cluster"
deploy normal
reached_minikube "profile name after a star"
PROFILE_MARK="" deploy no-star
reached_minikube "profile name alone"

info "The commands it prints go there too"
deploy no-address 1 ""
printed="$(grep 'kubectl .*port-forward' "$OUT" || true)"
if [ -z "$printed" ]; then
  bad "with no load balancer address, the script prints no port-forward command (exit $CODE)"
elif printf '%s\n' "$printed" | grep -vqE -- "--context[= ]$PROFILE( |\$)"; then
  bad "a printed port-forward command does not name the Minikube context: $(printf '%s\n' "$printed" | head -1)"
else
  ok "the printed port-forward commands name the Minikube context"
fi

# ---- stopping before anything changes ---------------------------------------------------------
# stopped <what> <what the message must name>
stopped() {
  if [ "$CODE" = 0 ]; then bad "$1: the script carried on"; else ok "$1: the script stops (exit $CODE)"; fi
  if [ -z "$(changes)" ]; then
    ok "$1: nothing was applied, deleted, installed or uninstalled"
  else
    bad "$1: the script still changed a cluster, starting with: $(changes | head -1)"
  fi
  if grep -qF -- "$2" "$OUT"; then ok "$1: the message names $2"; else bad "$1: the message does not name $2: $(tail -n 2 "$OUT")"; fi
}

info "No context for Minikube"
deploy no-context 0
stopped "kubectl has no context for Minikube" "$PROFILE"

info "No profile name"
# An empty --context means kubectl's current one, whatever cluster that is.
PROFILE="" deploy no-profile
stopped "Minikube gives no profile name" "minikube update-context"

info "No kubectl"
mkdir "$WORK/bin-no-kubectl"
cp -P "$BIN"/* "$WORK/bin-no-kubectl/"
rm "$WORK/bin-no-kubectl/kubectl"
STUB_PATH="$WORK/bin-no-kubectl" deploy no-kubectl
stopped "kubectl is not installed" "kubectl is not installed"

# ---- the values file --------------------------------------------------------------------------
info "One values file"
deploy values
if grep '^helm .*\bupgrade\b' "$CALLS" | grep -qE -- "(-f|--values)[= ]$TREE/minikube-values\.yaml( |\$)"; then
  ok "the script gives helm the repo's minikube-values.yaml"
else
  bad "the script does not give helm the repo's minikube-values.yaml: $(grep '^helm .*\bupgrade\b' "$CALLS" || echo "no helm upgrade")"
fi

new_tree no-values
rm "$WORK/no-values/minikube-values.yaml"
deploy no-values
# The namespace and MetalLB are set up before the clean-up, so only what destroys or installs counts.
if [ "$CODE" != 0 ] && ! grep -qE '^(kubectl .*\bdelete\b|helm .*\b(uninstall|upgrade|install)\b)' "$CALLS"; then
  ok "without minikube-values.yaml the script stops before it deletes anything (exit $CODE)"
else
  bad "without minikube-values.yaml the script went on (exit $CODE): $(grep -m1 -E '^(kubectl .*\bdelete\b|helm .*\b(uninstall|upgrade|install)\b)' "$CALLS" || echo "no change made")"
fi
if grep -qF "minikube-values.yaml" "$OUT" && [ ! -e "$TREE/minikube-values.yaml" ]; then
  ok "it names the missing file, and does not write a copy of its own"
else
  bad "it does not just name the missing file (own copy written: $(find "$TREE" -maxdepth 1 -name 'minikube-values.yaml' | wc -l | tr -d ' ')): $(tail -n 1 "$OUT")"
fi

copies="$(cd "$REPO_ROOT" && find . -name .git -prune -o -name '*minikube*values*.y*ml' -print | sort | tr '\n' ' ')"
if [ "$copies" = "./minikube-values.yaml " ]; then
  ok "minikube-values.yaml is the only copy of the Minikube values"
else
  bad "the Minikube values are in more than one file: $copies"
fi
if grep -q 'SERVER_ID' "$REPO_ROOT/minikube-values.yaml"; then
  ok "minikube-values.yaml says that an install with it needs a server ID"
else
  bad "minikube-values.yaml does not say that an install with it needs bridgelink.environment.SERVER_ID"
fi

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
