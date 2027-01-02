#!/usr/bin/env bash
#
# Checks that the chart README tells the truth about what the chart creates. The README is what
# `helm show readme` prints, and readers copy its resource names into kubectl commands, so a name
# that does not exist fails for them with "not found". This checks that:
#   - every resource name the README gives, written as <fullname>-<part> or
#     <release>-bridgelink-<part>, names a resource `helm template` renders, as one pod or as a
#     cluster, both for a release named bridgelink (the name the README's own install commands use)
#     and for one named acme;
#   - every svc/, deployment/, deploy/, statefulset/ and sts/ reference in the README uses the <fullname> placeholder,
#     so a name that is right for one release name only cannot come back;
#   - the steps for a new cluster, under "Setting one up", make every Secret and key that the pods
#     read with the values those steps give, so the pods can start;
#   - the values under "Moving a cluster back to one pod" give one pod that keeps reading its plugin
#     settings from the database, with the cluster's server ID, keystore and image;
#   - both READMEs give the addresses of the Ready and Alive checks, and only a cluster's pods keep
#     following Ready after the first success, as the chart README says;
#   - the README in the packaged chart links the EKS example values file with a full URL, since a
#     relative link leads nowhere outside GitHub;
#   - the kubectl command that lists an install's resources asks for every kind the chart renders;
#   - the text Helm prints after an install says BridgeLink is stopped when the pod count is 0;
#   - a few passages of both READMEs that were once wrong stay right: the settings and links they need
#     are there, and the wrong sentences are not;
#   - in the main README, the stack example connects to its own database, the command for the hardened
#     image renders that image under its own user, and every link to a section has a target;
#   - no file this check covers carries an internal tracker key.
#
# The chart names everything <fullname>-<part>, where <fullname> is the release name when it
# already contains "bridgelink", and <release>-bridgelink otherwise (bridgelink.fullname in
# charts/bridgelink/templates/_helpers.tpl).
#
# Lives under charts/ rather than test/ on purpose: build-images.yml runs the full multi-arch image
# build for any change under test/**, and a chart-only change should not pay for that. It also
# stays out of the published chart package.
#
# Needs no cluster and no Docker. Run from anywhere in the checkout:
#   bash charts/test/readme-test.sh
# CI passes the server ID flag the chart job uses in SID; without it a placeholder is used.
#
# Requires: helm, python3 with PyYAML.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
cd "$REPO_ROOT"

CHART="charts/bridgelink"
README="$CHART/README.md"
MAIN_README="README.md"
README_TMPL="$CHART/README.md.gotmpl"
VALUES="$CHART/values.yaml"
CHART_YAML="$CHART/Chart.yaml"
EKS_URL="https://github.com/Innovar-Healthcare/bridgelink-container/blob/main/charts/bridgelink/examples/eks-values.yaml"
RELEASES="bridgelink acme"
# A new install must set a server ID. SID holds the flag as CI writes it.
read -r -a SID_ARGS <<< "${SID:---set-string bridgelink.environment.SERVER_ID=00000000-0000-0000-0000-000000000001}"
WORK="$(mktemp -d)"
PASS=0 FAIL=0

# ---- helpers ----------------------------------------------------------------------------------
ok()   { echo "  PASS: $1"; PASS=$((PASS+1)); }
bad()  { echo "  FAIL: $1"; FAIL=$((FAIL+1)); }
info() { echo "== $1"; }
trap 'rm -rf "${WORK:?}"' EXIT

# present FILE... : PASS-free guard. Prints a FAIL naming each missing file and returns 1 if any is.
present() {
  local f missing=0
  for f in "$@"; do
    if [ ! -f "$f" ]; then bad "$f does not exist"; missing=1; fi
  done
  return "$missing"
}

# Runs a Python check. Each line it prints starting "PASS: " or "FAIL: " is counted.
py_check() {
  local out line
  out="$(python3 - "$@" 2>&1)" || true
  while IFS= read -r line; do
    case "$line" in
      PASS:\ *) ok "${line#PASS: }" ;;
      FAIL:\ *) bad "${line#FAIL: }" ;;
      "") ;;
      *) bad "unexpected output from a check: $line" ;;
    esac
  done <<< "$out"
}

python3 -c "import yaml" 2>/dev/null || python3 -m pip install --quiet pyyaml

# ---- what the chart renders -------------------------------------------------------------------
# Every optional resource on: the metrics Service, the listener Service (which needs one extra
# port), WebAdmin, and the bundled PostgreSQL, which is on by default.
OPTIONAL=(--set bridgelink.metrics.enabled=true --set bridgelink.metrics.tokenRequired=false
  --set bridgelink.listenerService.enabled=true
  --set-json 'bridgelink.extraPorts=[{"name":"mllp-adt","containerPort":6661}]'
  --set webadmin.enabled=true --set webadmin.acceptLicense=true)
# A cluster needs a 27.1 or later image and a keystore Secret. Nothing is pulled or read here.
CLUSTER=(--set bridgelink.cluster.enabled=true --set bridgelink.replicaCount=2
  --set-string bridgelink.image.tag=27.1.0 --set bridgelink.keystore.existingSecret=bridgelink-keystore)
info "Rendering the chart for: $RELEASES"
rendered_ok=1
for rel in $RELEASES; do
  if helm template "$rel" "$CHART" "${SID_ARGS[@]}" "${OPTIONAL[@]}" \
      > "$WORK/render-$rel.yaml" 2> "$WORK/render-$rel.err"; then
    ok "helm template renders release $rel with every optional resource on"
  else
    bad "helm template fails for release $rel: $(cat "$WORK/render-$rel.err")"
    rendered_ok=0
  fi
  # On its own, so a cluster that does not render leaves the one-pod checks below running.
  if helm template "$rel" "$CHART" "${SID_ARGS[@]}" "${OPTIONAL[@]}" "${CLUSTER[@]}" \
      > "$WORK/cluster-$rel.yaml" 2> "$WORK/cluster-$rel.err"; then
    ok "helm template renders release $rel as a cluster of two"
  else
    bad "helm template fails for release $rel as a cluster: $(cat "$WORK/cluster-$rel.err")"
    rm -f "$WORK/cluster-$rel.yaml"
  fi
done

# ---- resource names in the README -------------------------------------------------------------
info "Resource names in the README"
if present "$README" && [ "$rendered_ok" -eq 1 ]; then
  # shellcheck disable=SC2086  # RELEASES is a list of names
  py_check "$README" "$WORK" $RELEASES <<'PY'
import os, re, sys, yaml

readme, work, *releases = sys.argv[1:]
text = open(readme, encoding="utf-8").read()
lines = text.splitlines()

# The ## section each line is in, so the exemption below applies to one section only.
section_of = []
current = ""
for l in lines:
    if l.startswith("## "):
        current = l[3:].strip()
    section_of.append(current)

NAME = r"([a-z0-9]+(?:-[a-z0-9]+)*)"
refs = []  # (line number, section, placeholder form, part)
for n, l in enumerate(lines, 1):
    for m in re.finditer(r"<fullname>-" + NAME, l):
        refs.append((n, section_of[n - 1], "<fullname>", m.group(1)))
    for m in re.finditer(r"<release>-bridgelink-" + NAME, l):
        refs.append((n, section_of[n - 1], "<release>-bridgelink", m.group(1)))

# Resources the Upgrading section names as removed, which no current version renders.
REMOVED = {("Upgrading", "vmoptions"), ("Upgrading", "config")}

# The README names these parts today. A check that found none of them would be reading nothing.
parts = {p for _, _, _, p in refs}
want = {"bl", "bl-pods", "credentials", "appdata", "listeners", "metrics"}
if want <= parts:
    print(f"PASS: the README names {len(refs)} resources, covering {', '.join(sorted(want))}")
else:
    print(f"FAIL: the README names no resource for: {', '.join(sorted(want - parts))}")

for rel in releases:
    names = set()
    for render in (f"{work}/render-{rel}.yaml", f"{work}/cluster-{rel}.yaml"):
        if not os.path.exists(render):
            continue  # the cluster did not render, which has already failed above
        for d in yaml.safe_load_all(open(render, encoding="utf-8")):
            if not (d and d.get("metadata", {}).get("name")):
                continue
            name = d["metadata"]["name"]
            names.add(name)
            if d["kind"] == "StatefulSet":  # its pods have fixed names the README may give
                names.update(f"{name}-{i}" for i in range(d["spec"]["replicas"]))
    fullname = rel if "bridgelink" in rel else f"{rel}-bridgelink"
    wrong = []
    for n, sec, form, part in refs:
        if (sec, part) in REMOVED:
            continue
        prefix = fullname if form == "<fullname>" else f"{rel}-bridgelink"
        name = f"{prefix}-{part}"
        if name not in names:
            wrong.append(f"L{n} {form}-{part} gives {name}")
    if wrong:
        print(f"FAIL: for release {rel}, README names that helm template does not render: " + "; ".join(wrong))
    else:
        print(f"PASS: for release {rel}, every resource name in the README renders")

# kubectl references must use the placeholder, so they are right for any release name.
fixed = []
for n, l in enumerate(lines, 1):
    for m in re.finditer(r"\b(svc|deployment|deploy|statefulset|sts)/(\S+)", l):
        if not m.group(2).startswith("<fullname>-"):
            fixed.append(f"L{n} {m.group(0).rstrip('`.,;:)')}")
if fixed:
    print("FAIL: svc/, deployment/, deploy/, statefulset/ and sts/ references not written as <fullname>-<part>: " + "; ".join(fixed))
else:
    print("PASS: every svc/, deployment/, deploy/, statefulset/ and sts/ reference uses <fullname>")
PY
fi

# ---- the command that lists an install ---------------------------------------------------------
info "The command that lists an install's resources"
if present "$README" && [ "$rendered_ok" -eq 1 ] && [ -f "$WORK/cluster-acme.yaml" ]; then
  py_check "$README" "$WORK/render-acme.yaml" "$WORK/cluster-acme.yaml" <<'PY'
import re, sys, yaml

text = open(sys.argv[1], encoding="utf-8").read()
m = re.search(r"kubectl get (all[\w,]*) -l app\.kubernetes\.io/instance=<release>", text)
if not m:
    print("FAIL: the README has no 'kubectl get all,... -l app.kubernetes.io/instance=<release>' command")
    sys.exit(0)
asked = set(m.group(1).split(","))
# What `kubectl get all` covers, and the names kubectl takes for the rest.
ALL = {"Pod", "Service", "Deployment", "ReplicaSet", "StatefulSet", "DaemonSet", "Job", "CronJob"}
NAMES = {
    "PersistentVolumeClaim": {"pvc", "persistentvolumeclaim", "persistentvolumeclaims"},
    "PodDisruptionBudget": {"pdb", "poddisruptionbudget", "poddisruptionbudgets"},
}
kinds = {d["kind"] for f in sys.argv[2:] for d in yaml.safe_load_all(open(f, encoding="utf-8")) if d}
missed = sorted(k for k in kinds - ALL if not NAMES.get(k, {k.lower(), k.lower() + "s"}) & asked)
if missed:
    print(f"FAIL: 'kubectl get {m.group(1)}' leaves out what the chart creates: {', '.join(missed)}")
else:
    print(f"PASS: 'kubectl get {m.group(1)}' lists all {len(kinds)} kinds the chart creates")
PY
fi

# ---- the steps for a new cluster --------------------------------------------------------------
info "The steps for a new cluster"
if present "$README"; then
  # Splits the section into its values, and the Secrets and keys its commands make.
  py_check "$README" "$WORK/new-cluster-values.yaml" "$WORK/new-cluster-secrets.json" <<'PY'
import json, re, sys, textwrap

text = open(sys.argv[1], encoding="utf-8").read()
m = re.search(r"^### Setting one up\n(.*?)^##+ ", text, re.S | re.M)
if not m:
    print("FAIL: no '### Setting one up' section")
    sys.exit(0)
section = m.group(1)
values = [textwrap.dedent(b) for b in re.findall(r"^ *```yaml\n(.*?)^ *```", section, re.S | re.M)]
if len(values) != 1:
    print(f"FAIL: 'Setting one up' has {len(values)} yaml blocks, expected the one with its values")
    sys.exit(0)

made = {}
commands = re.sub(r"\\\n\s*", " ", section)  # a command wrapped with backslashes is one line
for name, rest in re.findall(r"kubectl create secret generic ([\w.-]+)([^\n`]*)", commands):
    keys = made.setdefault(name, [])
    for arg in re.findall(r"--from-(?:file|literal)[= ](\S+)", rest):
        # --from-file=PATH, with no key, names the key after the file.
        keys.append(arg.split("=", 1)[0].rsplit("/", 1)[-1])
open(sys.argv[2], "w", encoding="utf-8").write(values[0])
json.dump(made, open(sys.argv[3], "w", encoding="utf-8"))
print(f"PASS: 'Setting one up' gives its values, and commands that make: {', '.join(sorted(made)) or 'no Secret'}")
PY

  if [ -f "$WORK/new-cluster-values.yaml" ]; then
    if helm template bridgelink "$CHART" -f "$WORK/new-cluster-values.yaml" \
        > "$WORK/new-cluster.yaml" 2> "$WORK/new-cluster.err"; then
      py_check "$WORK/new-cluster.yaml" "$WORK/new-cluster-secrets.json" <<'PY'
import json, sys, yaml

docs = [d for d in yaml.safe_load_all(open(sys.argv[1], encoding="utf-8")) if d]
have = {k: set(v) for k, v in json.load(open(sys.argv[2], encoding="utf-8")).items()}
for d in docs:
    if d["kind"] == "Secret":
        have.setdefault(d["metadata"]["name"], set()).update({**(d.get("data") or {}), **(d.get("stringData") or {})})

# Every Secret the pods cannot start without: (name, key), or (name, None) for the whole Secret.
reads = set()
sets = [d for d in docs if d["kind"] == "StatefulSet"]
for d in sets:
    spec = d["spec"]["template"]["spec"]
    for c in spec["containers"] + (spec.get("initContainers") or []):
        for e in c.get("env") or []:
            ref = (e.get("valueFrom") or {}).get("secretKeyRef")
            if ref and not ref.get("optional"):
                reads.add((ref["name"], ref["key"]))
        for e in c.get("envFrom") or []:
            ref = e.get("secretRef")
            if ref and not ref.get("optional"):
                reads.add((ref["name"], None))
    for v in spec.get("volumes") or []:
        sources = [("secretName", v["secret"])] if "secret" in v else []
        sources += [("name", s["secret"]) for s in (v.get("projected") or {}).get("sources") or [] if "secret" in s]
        for field, s in sources:
            if not s.get("optional"):
                reads |= {(s[field], i["key"]) for i in s.get("items") or []} or {(s[field], None)}

missing = []
for name, key in sorted(reads, key=str):
    if name not in have:
        missing.append(f"Secret {name}" + (f" (key {key})" if key else ""))
    elif key and key not in have[name]:
        missing.append(f"key {key} in Secret {name}")
if not sets or not reads:
    print("FAIL: the values in 'Setting one up' render no StatefulSet that reads a Secret, so there is nothing to check")
elif missing:
    print(f"FAIL: the pods of a new cluster read what no step in 'Setting one up' makes: {'; '.join(missing)}")
else:
    print(f"PASS: 'Setting one up' makes all {len(reads)} Secret keys the pods of a new cluster read")
PY
    else
      bad "helm template fails with the values in 'Setting one up': $(cat "$WORK/new-cluster.err")"
    fi
  fi
fi

# ---- the steps back to one pod ----------------------------------------------------------------
info "The steps back to one pod"
if present "$README" && [ -f "$WORK/new-cluster-values.yaml" ] && [ -s "$WORK/new-cluster.yaml" ]; then
  py_check "$README" "$WORK/one-pod-values.yaml" <<'PY'
import re, sys, textwrap

text = open(sys.argv[1], encoding="utf-8").read()
m = re.search(r"^### Moving a cluster back to one pod\n(.*?)^##+ ", text, re.S | re.M)
if not m:
    print("FAIL: no '### Moving a cluster back to one pod' section")
    sys.exit(0)
values = [textwrap.dedent(b) for b in re.findall(r"^ *```yaml\n(.*?)^ *```", m.group(1), re.S | re.M)]
if len(values) != 1:
    print(f"FAIL: 'Moving a cluster back to one pod' has {len(values)} yaml blocks, expected the one with its values")
    sys.exit(0)
open(sys.argv[2], "w", encoding="utf-8").write(values[0])
print("PASS: 'Moving a cluster back to one pod' gives its values")
PY

  if [ -f "$WORK/one-pod-values.yaml" ]; then
    # Over the values the cluster was set up with, as someone following both sections has them.
    if helm template bridgelink "$CHART" -f "$WORK/new-cluster-values.yaml" -f "$WORK/one-pod-values.yaml" \
        > "$WORK/one-pod.yaml" 2> "$WORK/one-pod.err"; then
      py_check "$WORK/new-cluster.yaml" "$WORK/one-pod.yaml" <<'PY'
import sys, yaml

def workloads(path):
    docs = [d for d in yaml.safe_load_all(open(path, encoding="utf-8")) if d]
    return [d for d in docs if d["kind"] in ("Deployment", "StatefulSet") and d["metadata"]["name"] == "bridgelink-bl"]

def settings(workload):
    spec = workload["spec"]["template"]["spec"]
    env = {e["name"]: e.get("value", e.get("valueFrom")) for e in spec["containers"][0]["env"]}
    keystore = [v["secret"]["secretName"] for v in spec["volumes"] if v["name"] == "keystore"]
    return env, {"server ID": env.get("SERVER_ID"), "keystore Secret": keystore, "image": spec["containers"][0]["image"]}

(cluster,), after = workloads(sys.argv[1]), workloads(sys.argv[2])
shape = [(d["kind"], d["spec"]["replicas"]) for d in after]
if shape != [("Deployment", 1)]:
    print(f"FAIL: the steps back to one pod render {shape}, expected one Deployment of one pod")
    sys.exit(0)
print("PASS: the steps back to one pod render one Deployment of one pod, and no StatefulSet")
env, kept = settings(after[0])
provider = env.get("MP_EXTENSION_PROPERTIES_PROVIDER")
if provider == "database":
    print("PASS: the one pod keeps reading its plugin settings from the database, so a plugin stays off")
else:
    print(f"FAIL: MP_EXTENSION_PROPERTIES_PROVIDER is {provider!r} after the steps, so plugins turned off come back on")
_, had = settings(cluster)
changed = [f"{k} was {had[k]!r}, now {kept[k]!r}" for k in had if not had[k] or kept[k] != had[k]]
if changed:
    print("FAIL: the steps back to one pod change " + "; ".join(changed))
else:
    print("PASS: the one pod has the cluster's server ID, keystore Secret and image")
PY
    else
      bad "helm template fails with the values in 'Moving a cluster back to one pod': $(cat "$WORK/one-pod.err")"
    fi
  fi
fi

# ---- the text after an install -----------------------------------------------------------------
info "The text Helm prints after an install"
# notes NAME ARGS... : what `helm install` prints for these settings, into $WORK/notes-NAME.txt.
notes() {
  local name="$1"; shift
  if ! helm install acme "$CHART" --namespace health --dry-run=client "${SID_ARGS[@]}" "$@" \
      > "$WORK/install-$name.txt" 2> "$WORK/install-$name.err"; then
    bad "helm install --dry-run fails ($name): $(cat "$WORK/install-$name.err")"
    return
  fi
  sed -n '/^NOTES:/,$p' "$WORK/install-$name.txt" > "$WORK/notes-$name.txt"
}
RECOVERY=(--set-string bridgelink.environment.MP_SERVER_MESSAGERECOVERY_ENABLED=true)
notes one-pod
notes one-pod-stopped --set bridgelink.replicaCount=0
notes cluster "${CLUSTER[@]}" "${RECOVERY[@]}"
notes cluster-stopped "${CLUSTER[@]}" "${RECOVERY[@]}" --set bridgelink.replicaCount=0
py_check "$WORK" <<'PY'
import os, re, sys

def text(name):
    path = f"{sys.argv[1]}/notes-{name}.txt"
    return " ".join(open(path, encoding="utf-8").read().split()) if os.path.exists(path) else ""

STOPPED = re.compile(r"BridgeLink is stopped", re.I)
PODS = "kubectl get pods --namespace health -l app=bl,app.kubernetes.io/instance=acme"
for name, what in [("one-pod-stopped", "one pod"), ("cluster-stopped", "a cluster")]:
    t = text(name)
    lacks = []
    if not STOPPED.search(t):
        lacks.append("that BridgeLink is stopped")
    if PODS not in t:
        lacks.append("the command that shows whether the pods are gone")
    if "bridgelink.replicaCount" not in t:
        lacks.append("bridgelink.replicaCount, the setting that starts it again")
    starting = "cluster of 0" in t or "start one at a time" in t
    if lacks or starting:
        print(f"FAIL: with a pod count of 0, the text for {what} does not say: {'; '.join(lacks) or 'nothing missing'}"
              + (". It says pods are starting" if starting else ""))
    else:
        print(f"PASS: with a pod count of 0, the text for {what} says BridgeLink is stopped, how to check, and what starts it")

if text("one-pod") and not STOPPED.search(text("one-pod")):
    print("PASS: the text for one running pod does not say BridgeLink is stopped")
else:
    print("FAIL: the text for one running pod is missing, or says BridgeLink is stopped")
t = text("cluster")
if "This is a cluster of 2 BridgeLink pods, which start one at a time" in t and not STOPPED.search(t):
    print("PASS: the text for a running cluster gives its pod count and says the pods start one at a time")
else:
    print("FAIL: the text for a running cluster does not say that its 2 pods start one at a time")
for name in ("cluster", "cluster-stopped"):
    if "Back up Secret bridgelink-keystore" in text(name) and "message recovery is on" in text(name):
        print(f"PASS: the {name} text keeps the keystore backup note and the message recovery warning")
    else:
        print(f"FAIL: the {name} text lacks the keystore backup note or the message recovery warning")
PY

# ---- what a pod's readiness follows ------------------------------------------------------------
info "What a pod's readiness follows after the first success"
if present "$README" "$WORK/render-bridgelink.yaml" "$WORK/cluster-bridgelink.yaml"; then
  # The same cluster, whose owner set the variable before the chart did, in each place it can go.
  always='{"BL_HEALTH_ALWAYS_STATUS":"true"}' entry='[{"name":"BL_HEALTH_ALWAYS_STATUS","value":"true"}]'
  for place in "environment=$always" "extraEnv=$entry"; do
    helm template bridgelink "$CHART" "${SID_ARGS[@]}" "${OPTIONAL[@]}" "${CLUSTER[@]}" \
      --set-json "bridgelink.$place" > "$WORK/always-${place%%=*}.yaml" 2> "$WORK/always.err" \
      || bad "helm template fails for a cluster with BL_HEALTH_ALWAYS_STATUS in ${place%%=*}: $(cat "$WORK/always.err")"
  done
  # And one whose owner turned it off, which the chart must leave off.
  never='{"BL_HEALTH_ALWAYS_STATUS":"false"}' entry='[{"name":"BL_HEALTH_ALWAYS_STATUS","value":"false"}]'
  for place in "environment=$never" "extraEnv=$entry"; do
    helm template bridgelink "$CHART" "${SID_ARGS[@]}" "${OPTIONAL[@]}" "${CLUSTER[@]}" \
      --set-json "bridgelink.$place" > "$WORK/never-${place%%=*}.yaml" 2> "$WORK/never.err" \
      || bad "helm template fails for a cluster with BL_HEALTH_ALWAYS_STATUS off in ${place%%=*}: $(cat "$WORK/never.err")"
  done
  py_check "$README" "$WORK" <<'PY'
import re, sys, yaml

readme, work = open(sys.argv[1], encoding="utf-8").read(), sys.argv[2]
NAME = "BL_HEALTH_ALWAYS_STATUS"

def values(render):
    """What the BridgeLink container of a render sets the variable to, once per entry."""
    with open(f"{work}/{render}.yaml", encoding="utf-8") as f:
        pods = [d["spec"]["template"]["spec"] for d in yaml.safe_load_all(f) if d
                and d["kind"] in ("Deployment", "StatefulSet") and d["metadata"]["name"].endswith("-bl")]
    if len(pods) != 1:
        return f"{len(pods)} BridgeLink workloads"
    return [e.get("value") for e in pods[0]["containers"][0]["env"] if e["name"] == NAME]

for render, want, what in (
        ("cluster-bridgelink", ["true"], "a cluster's pods keep following Ready"),
        ("always-environment", ["true"], "a cluster that already sets it in environment has it once"),
        ("always-extraEnv", ["true"], "a cluster that already sets it in extraEnv has it once"),
        ("never-environment", ["false"], "a cluster that turns it off in environment keeps it off"),
        ("never-extraEnv", ["false"], "a cluster that turns it off in extraEnv keeps it off"),
        ("render-bridgelink", [], "one pod does not keep following Ready unless it is asked to")):
    got = values(render)
    print(f"PASS: {what}" if got == want else f"FAIL: {what}: {NAME} is {got}, expected {want}")

row = re.search(rf"^\| `{NAME}` \| `true` \|", readme, re.M)
print("PASS: the chart README lists it with the settings a cluster gets" if row else
      f"FAIL: the chart README does not list {NAME} as `true` in the table of settings a cluster gets")
PY
fi

# ---- passages of the chart README --------------------------------------------------------------
info "Passages of the chart README"
if present "$README" "$MAIN_README"; then
  py_check "$README" "$MAIN_README" <<'PY'
import re, sys

text = open(sys.argv[1], encoding="utf-8").read()
main = open(sys.argv[2], encoding="utf-8").read()

def section(title):
    """The section under a heading, up to the next heading of its level or above, on one line."""
    m = re.search(rf"^(#+) {re.escape(title)}\n(.*?)(?=^#{{1,6}} |\Z)", text, re.S | re.M)
    if not m:
        return ""
    end = re.compile(rf"^#{{1,{len(m.group(1))}}} ", re.M)
    rest = text[m.end(1) + 1 + len(title):]
    stop = end.search(rest)
    return " ".join(rest[: stop.start() if stop else len(rest)].split())

def check(what, body, needs, wrong=()):
    if not body:
        print(f"FAIL: {what}: its section is missing")
        return
    lacks = [k for k, rx in needs.items() if not re.search(rx, body)]
    still = [w for w in wrong if w in body]
    if lacks or still:
        parts = ([f"does not give {', '.join(lacks)}"] if lacks else []) + ([f"still says: {' | '.join(still)}"] if still else [])
        print(f"FAIL: {what} {', and '.join(parts)}")
    else:
        print(f"PASS: {what} gives {', '.join(needs)}")

LOGIN = r"https://github\.com/Innovar-Healthcare/bridgelink-container(/blob/main/README\.md)?/?#default-admin-login"
check("the first login step", section("Testing the Deployment"),
      {"the release that restricts it (26.12)": r"26\.12", "a full link to the main README's section on it": LOGIN})
upgrading = section("Upgrading")
check("Upgrading", upgrading,
      {"the release that restricts weak and expired passwords (26.12)": r"26\.12", "the refusal (HTTP 403)": r"\b403\b",
       "a full link to the main README's section on it": LOGIN})
check("the health checks", " ".join(text.split()),
      {"the address of the Ready check": r"/api/health/ready\b", "the address of the Alive check": r"/api/health/alive\b"})
if '<a name="default-admin-login"></a>' in main:
    print("PASS: the main README has the section those links go to")
else:
    print("FAIL: the main README has no default-admin-login anchor")

check("Message recovery", section("Message recovery"),
      {"that a pod that restarts finishes its messages": r"(?i)\brestart(s|ed|ing)?\b[^.]*\bfinish|\bfinish[^.]*\brestart(s|ed|ing)?\b",
       "the full stop for a pod that does not come back": r"(?i)stop the channel on every server",
       "when that is": r"(?i)(not|never) come back"},
      ["To finish the messages a crashed or stopped pod left while other pods run the channel"])
check("Troubleshooting", section("Troubleshooting"),
      {"the default heap (75%)": r"75%", "the setting it comes from": r"bridgelink\.resources\.limits\.memory"},
      ["The heap is 256 MB unless you set it"])
check("Architecture", section("Architecture"), {"a cluster's PodDisruptionBudget": r"PodDisruptionBudget"})
check("From a download URL", section("From a download URL"),
      {"that the log leaves out the query string": r"(?i)query string"})
check("Dashboard and alert rules", section("Dashboard and alert rules"),
      {"that the dashboard names servers by hostname": r"(?i)\bhostname\b"})
PY
fi

# ---- the main README ---------------------------------------------------------------------------
info "The main README"
if present "$MAIN_README"; then
  py_check "$MAIN_README" "$CHART" "${SID_ARGS[@]}" <<'PY'
import re, subprocess, sys, yaml

path, chart, *sid = sys.argv[1:]
text = open(path, encoding="utf-8").read()
lines = text.splitlines()

def between(start, end):
    m = re.search(start + r"(.*?)" + end, text, re.S | re.M)
    return " ".join(m.group(1).split()) if m else ""

def result(good, passed, failed):
    print(f"PASS: {passed}" if good else f"FAIL: {failed}")

# Settings. MP_DATABASE_RETRY_WAIT works: both images turn it into the server's own property.
unread = [s for s in ("MP_DATABASE_MAX_RETRY", "MP_DB_SCHEMA", "MP_DATABASE_DBNAME") if re.search(rf"\b{s}\b", text)]
result(not unread, "it gives no database setting that the server ignores",
       f"it gives database settings that the server ignores: {', '.join(unread)}")
gone = [s for s in ("MP_DATABASE_CONNECTION_MAXRETRY", "MP_DATABASE_RETRY_WAIT") if f"#### `{s}`" not in text]
result(not gone, "it describes both retry settings the server reads",
       f"it has no heading for: {', '.join(gone)}")

# The stack example, read as Compose reads it.
stacks = [b for b in re.findall(r"^```yaml\n(.*?)^```", text, re.S | re.M) if "MP_DATABASE_URL" in b]
if len(stacks) != 1:
    print(f"FAIL: {len(stacks)} yaml examples set MP_DATABASE_URL, expected the one stack example")
else:
    services = yaml.safe_load(stacks[0])["services"]
    env = {n: dict(e.split("=", 1) for e in s.get("environment") or []) for n, s in services.items()}
    bl = next(e for e in env.values() if "MP_DATABASE_URL" in e)
    m = re.fullmatch(r"jdbc:postgresql://([^:/]+)(?::\d+)?/(\w+)", bl["MP_DATABASE_URL"])
    host, name = m.groups() if m else (bl["MP_DATABASE_URL"], None)
    db = env.get(host)
    if db is None:
        print(f"FAIL: the stack example connects to {host}, which is none of its services ({', '.join(services)})")
    else:
        want = (db.get("POSTGRES_DB"), db.get("POSTGRES_USER"), db.get("POSTGRES_PASSWORD"))
        got = (name, bl.get("MP_DATABASE_USERNAME"), bl.get("MP_DATABASE_PASSWORD"))
        result(got == want, "the stack example connects to the database its own service creates",
               f"the stack example uses database, user and password {got}, but its service creates {want}")
fixed = [f"L{n}" for n, l in enumerate(lines, 1) if re.search(r"jdbc:\w+://\d+\.\d+\.\d+\.\d+", l)]
result(not fixed, "no database URL is a fixed address a reader does not have",
       f"database URLs with a fixed address: {', '.join(fixed)}")

# The Helm command for the hardened image: what the chart renders with the settings it gives.
for n, l in enumerate(lines, 1):
    if "bridgelink.runAsUser=65532" not in l:
        continue
    sets = re.findall(r"--set(?:-string)? (bridgelink\.[\w.]+=[^\s`]+)", l)
    args = [a for s in sets for a in ("--set-string" if ".tag=" in s else "--set", s)]
    r = subprocess.run(["helm", "template", "bl", chart, *sid, *args], capture_output=True, text=True)
    pods = [d["spec"]["template"]["spec"] for d in yaml.safe_load_all(r.stdout or "") if d and d["kind"] == "Deployment"
            and d["metadata"]["name"].endswith("-bl")]
    if not pods:
        print(f"FAIL: L{n}: the chart does not render with the hardened image's settings: {r.stderr.strip()[:200]}")
        continue
    image, ctx = pods[0]["containers"][0]["image"], pods[0]["securityContext"]
    user = (ctx.get("runAsUser"), ctx.get("runAsGroup"))
    result("-dhi" in image and user == (65532, 65532), f"L{n}: the hardened image's settings render {image} as user 65532",
           f"L{n}: the hardened image's settings render {image} as user and group {user}, which is not the hardened image as 65532")
if "bridgelink.runAsUser=65532" not in text:
    print("FAIL: it gives no Helm settings for the hardened image")
wrong = "always verifies TLS regardless of `ALLOW_INSECURE`"
result(wrong not in " ".join(lines), "it does not say the standard image ignores ALLOW_INSECURE for the keystore",
       "it still says the standard image's keystore download ignores ALLOW_INSECURE")

# Kubernetes probes.
k8s = between(r"^### Kubernetes\n", r"^------------")
# The last two were true of every pod before a cluster's pods followed Ready.
stale = [s for s in ("readiness already removes the pod from the Service", "Readiness still uses the status body",
                     "Readiness checks the status only until the server has first been ready, like the `HEALTHCHECK`. After "
                     "that, **a database outage does not take the pod out of the Service**",
                     "makes readiness follow the database again, and leaks a server thread per probe during an outage") if s in k8s]
lacks = [k for k, rx in {"a cluster's probes": r"(?i)\bcluster\b", "BL_HEALTH_ALWAYS_STATUS": r"BL_HEALTH_ALWAYS_STATUS",
                              "/api/health/ready": r"/api/health/ready\b", "/api/health/alive": r"/api/health/alive\b"}.items()
         if not re.search(rx, k8s)]
result(k8s and not stale and not lacks, "the Kubernetes section covers a cluster's probes and what readiness checks after the first success",
       f"the Kubernetes section still says {stale}, and does not give {lacks}")

# The server ID, and the folder that also holds the keystore.
sid_text = between(r"^#### `SERVER_ID`\n", r"^------------")
result("preferred over storing" not in sid_text and "(#keystore-passwords)" in sid_text and "appdata" in sid_text,
       "SERVER_ID says to keep appdata, and links to why",
       "SERVER_ID does not say to keep appdata with a link to #keystore-passwords, or still prefers the variable over it")

# MySQL 8 and the secret file.
result("default-authentication-plugin" not in text and "allowPublicKeyRetrieval=true" in text,
       "it gives the MySQL 8 setting that works, and not the removed one",
       "it still gives --default-authentication-plugin, or does not give allowPublicKeyRetrieval=true")
secrets = between(r"^## Using Docker Secrets.*?\n", r"^## ")
files = set(re.findall(r"/local/path/to/([\w.]+)", secrets)) | set(re.findall(r"\*\*([\w]+\.\w+)\*\*", secrets))
result(files == {"secret.properties"}, "the Docker secrets example uses one file name, secret.properties",
       f"the Docker secrets example names its one file {len(files)} ways: {', '.join(sorted(files))}")

# Links to sections: an <a name>, or the id GitHub gives a heading.
targets = set(re.findall(r"<a (?:name|id) ?=\"([^\"]+)\"", text))
code = False
for l in lines:
    if l.startswith("```"):
        code = not code
    m = None if code else re.match(r"#+ (.*)", l)
    if m:
        title = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", m.group(1))
        targets.add(re.sub(r"[^\w\- ]", "", title.lower()).replace(" ", "-"))
links = [(n, t) for n, l in enumerate(lines, 1) for t in re.findall(r"\]\(#([^)]+)\)", l)]
dead = [f"L{n} #{t}" for n, t in links if t not in targets]
result(links and not dead, f"all {len(links)} links to a section have a target", f"links to a section that does not exist: {', '.join(dead)}")
PY
fi

# ---- the README in the packaged chart ---------------------------------------------------------
info "helm show readme on the packaged chart"
if helm package "$CHART" -d "$WORK/pkg" > "$WORK/package.out" 2>&1; then
  pkg="$(find "$WORK/pkg" -name 'bridgelink-*.tgz' | head -n 1)"
  if [ -n "$pkg" ] && helm show readme "$pkg" > "$WORK/shown-readme.md" 2> "$WORK/show.err"; then
    py_check "$WORK/shown-readme.md" "$EKS_URL" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
url = sys.argv[2]
if f"]({url})" in text:
    print("PASS: helm show readme links the EKS example values file with a full URL")
else:
    print(f"FAIL: helm show readme has no link to {url}")
rel = re.findall(r"\]\((examples/[^)]*)\)", text)
if rel:
    print(f"FAIL: helm show readme has relative examples links, which lead nowhere outside GitHub: {', '.join(rel)}")
else:
    print("PASS: helm show readme has no relative examples link")
PY
  else
    bad "helm show readme fails on the packaged chart: $(cat "$WORK/show.err" 2>/dev/null)"
  fi
else
  bad "helm package fails: $(cat "$WORK/package.out")"
fi

# ---- no tracker keys ---------------------------------------------------------------------------
info "No internal tracker keys"
if present "$README" "$README_TMPL" "$VALUES" "$CHART_YAML"; then
  py_check "$README" "$README_TMPL" "$VALUES" "$CHART_YAML" charts/test/readme-test.sh charts/test/minikube-test.sh minikube-values.yaml scripts/deploy-minikube.sh <<'PY'
import re, sys
key = re.compile(r"\b(IRT|AILAB|OPS)-[0-9]+")
hits = []
for f in sys.argv[1:]:
    for n, l in enumerate(open(f, encoding="utf-8"), 1):
        hits += [f"{f}:{n}: {m.group(0)}" for m in key.finditer(l)]
if hits:
    print("FAIL: tracker keys in public files: " + ", ".join(hits))
else:
    print("PASS: no tracker key in the chart README, its template, values.yaml, Chart.yaml, this script or the Minikube files")
PY
fi

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
