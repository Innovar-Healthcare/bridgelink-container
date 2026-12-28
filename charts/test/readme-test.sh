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
#   - the README in the packaged chart links the EKS example values file with a full URL, since a
#     relative link leads nowhere outside GitHub;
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
# A cluster needs a 27.3 image and a keystore Secret. Nothing is pulled or read here.
CLUSTER=(--set bridgelink.cluster.enabled=true --set bridgelink.replicaCount=2
  --set-string bridgelink.image.tag=27.3.0 --set bridgelink.keystore.existingSecret=bridgelink-keystore)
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
  py_check "$README" "$README_TMPL" "$VALUES" "$CHART_YAML" charts/test/readme-test.sh <<'PY'
import re, sys
key = re.compile(r"\b(IRT|AILAB|OPS)-[0-9]+")
hits = []
for f in sys.argv[1:]:
    for n, l in enumerate(open(f, encoding="utf-8"), 1):
        hits += [f"{f}:{n}: {m.group(0)}" for m in key.finditer(l)]
if hits:
    print("FAIL: tracker keys in public files: " + ", ".join(hits))
else:
    print("PASS: no tracker key in the chart README, its template, values.yaml, Chart.yaml or this script")
PY
fi

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
