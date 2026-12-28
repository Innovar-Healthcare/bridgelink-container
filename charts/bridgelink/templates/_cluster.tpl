{{/*
What only a cluster needs (bridgelink.cluster.enabled): the settings every pod must share, the
settings refused because they would break it, how its pods stop, and the checks that stop an unsafe
upgrade.
*/}}

{{/*
"true" when the release is a cluster. The default covers `helm upgrade --reuse-values` from a chart
that had no such value.
*/}}
{{- define "bridgelink.cluster.enabled" -}}
{{- if (.Values.bridgelink.cluster | default dict).enabled -}}true{{- end -}}
{{- end }}

{{/*
The variables every pod of a cluster must run with, as JSON: sign-ins kept in the database and not
in one pod's memory, and the configuration map and plugin settings read from the database.
bridgelink.podTemplate sets them, and bridgelink.cluster.validate refuses any other value.
*/}}
{{- define "bridgelink.cluster.sharedEnv" -}}
{{- dict
  "MP_SERVER_API_SESSIONSTORE" "true"
  "MP_SERVER_API_SESSIONCACHE" "none"
  "MP_CONFIGURATIONMAP_LOCATION" "database"
  "MP_EXTENSION_PROPERTIES_PROVIDER" "database"
  | toJson -}}
{{- end }}

{{/*
The entry for one variable in a list of container variables, as JSON, or {} when there is none. The
last of two entries with one name is the one Kubernetes uses. Takes (list <entries> "NAME").
*/}}
{{- define "bridgelink.cluster.lastEnv" -}}
{{- $name := index . 1 -}}
{{- $found := dict -}}
{{- range index . 0 -}}
{{- if eq .name $name -}}{{- $found = . -}}{{- end -}}
{{- end -}}
{{- toJson $found -}}
{{- end }}

{{/*
What the user's values say about one variable, as JSON: {"value": <string>, "extra": <bool>,
"from": <the kind of valueFrom, or empty>}. Takes (list $ "NAME"). An extraEnv entry beats
environment.
*/}}
{{- define "bridgelink.cluster.userEnv" -}}
{{- $name := index . 1 -}}
{{- $bl := (index . 0).Values.bridgelink -}}
{{- $extra := include "bridgelink.cluster.lastEnv" (list $bl.extraEnv $name) | fromJson -}}
{{- if $extra -}}
{{- dict "value" (include "bridgelink.envString" $extra.value) "extra" true "from" (keys ($extra.valueFrom | default dict) | first | default "") | toJson -}}
{{- else -}}
{{- dict "value" (include "bridgelink.envString" (get $bl.environment $name)) "extra" false "from" "" | toJson -}}
{{- end -}}
{{- end }}

{{/*
Whether message recovery is on in a cluster, "true" or "false": off unless the user turns it on.
*/}}
{{- define "bridgelink.cluster.recovery" -}}
{{- (include "bridgelink.cluster.userEnv" (list $ "MP_SERVER_MESSAGERECOVERY_ENABLED") | fromJson).value | default "false" -}}
{{- end }}

{{/*
Fails the render on settings that are unsafe with more than one pod, naming the setting to change.
Channel Coordinator is not checked: a cluster runs without it, and the chart cannot see it.
*/}}
{{- define "bridgelink.cluster.validate" -}}
{{- $bl := .Values.bridgelink -}}
{{- if not (include "bridgelink.cluster.enabled" .) -}}
{{- if gt (int $bl.replicaCount) 1 -}}
{{- fail (printf "bridgelink.replicaCount is %d, but without bridgelink.cluster.enabled=true this chart runs one pod. Set bridgelink.cluster.enabled=true to run a cluster (see \"Running a cluster\" in the chart README), or set bridgelink.replicaCount to 1." (int $bl.replicaCount)) -}}
{{- end -}}
{{- else -}}
{{- if not $bl.keystore.existingSecret -}}
{{- fail "bridgelink.keystore.existingSecret is required with bridgelink.cluster.enabled: every pod must use the same data-encryption key, or one pod could not read what another stored. See \"Running a cluster\" in the chart README for how to make the Secret." -}}
{{- end -}}
{{- /* Kubernetes puts the StatefulSet's name and an 11-character suffix in a pod label, which holds
63. Over that it creates the StatefulSet and never a pod. */ -}}
{{- $fullname := include "bridgelink.fullname" . -}}
{{- if gt (len $fullname) 49 -}}
{{- fail (printf "the release's full name %q is %d characters, and bridgelink.cluster.enabled needs 49 or fewer. Set fullnameOverride to a shorter name." $fullname (len $fullname)) -}}
{{- end -}}
{{- $db := include "bridgelink.cluster.userEnv" (list $ "MP_DATABASE") | fromJson -}}
{{- if or $db.from (ne $db.value "postgres") -}}
{{- fail (printf "MP_DATABASE must be the plain value \"postgres\" with bridgelink.cluster.enabled, not %s: a cluster runs on PostgreSQL only." (ternary (printf "read through %s" $db.from) (quote $db.value) (ne $db.from ""))) -}}
{{- end -}}
{{- /* A URL read from a Secret is allowed: the chart cannot see it. */ -}}
{{- $url := include "bridgelink.cluster.userEnv" (list $ "MP_DATABASE_URL") | fromJson -}}
{{- if not $url.from -}}
{{- $address := $url.value -}}
{{- if not $url.extra -}}
{{- $address = include "bridgelink.databaseUrl" . -}}
{{- end -}}
{{- /* The value is left out of the message: a JDBC URL can carry a password. */ -}}
{{- if not (hasPrefix "jdbc:postgresql:" $address) -}}
{{- fail "MP_DATABASE_URL must start with jdbc:postgresql: with bridgelink.cluster.enabled: a cluster runs on PostgreSQL only." -}}
{{- end -}}
{{- end -}}
{{- $id := include "bridgelink.cluster.userEnv" (list $ "SERVER_ID") | fromJson -}}
{{- if or (has $id.from (list "fieldRef" "resourceFieldRef")) (contains "$(" $id.value) (and $id.extra (not $id.from) (not (trim $id.value))) -}}
{{- fail "SERVER_ID must be one fixed ID for every pod with bridgelink.cluster.enabled, not a pod field, a $(VARIABLE) reference or empty: a pod with an ID of its own could not finish another pod's messages. Set bridgelink.environment.SERVER_ID, or read it from a Secret in bridgelink.extraEnv." -}}
{{- end -}}
{{- range $name, $want := include "bridgelink.cluster.sharedEnv" . | fromJson -}}
{{- $set := include "bridgelink.cluster.userEnv" (list $ $name) | fromJson -}}
{{- /* Blank in environment is unset, and the chart then sets it; blank in extraEnv reaches the pod. */ -}}
{{- if and (or $set.extra $set.value) (or $set.from (ne $set.value $want)) -}}
{{- fail (printf "%s must be %q with bridgelink.cluster.enabled, because every pod has to share it. The chart sets it: remove it from bridgelink.environment and bridgelink.extraEnv." $name $want) -}}
{{- end -}}
{{- end -}}
{{- $recovery := include "bridgelink.cluster.userEnv" (list $ "MP_SERVER_MESSAGERECOVERY_ENABLED") | fromJson -}}
{{- /* BridgeLink takes anything but "false" as on, so a typo would send messages twice. */ -}}
{{- if and (or $recovery.extra $recovery.value) (or $recovery.from (not (has $recovery.value (list "true" "false")))) -}}
{{- fail "MP_SERVER_MESSAGERECOVERY_ENABLED must be the plain value \"true\" or \"false\" with bridgelink.cluster.enabled. Leave it out for \"false\"; see \"Running a cluster\" in the chart README before turning it on." -}}
{{- end -}}
{{- /* A tag that does not start with a version, such as a commit id, is let through. */ -}}
{{- $tag := toString ($bl.image.tag | default .Chart.AppVersion) -}}
{{- $version := regexFind "^v?[0-9]+\\.[0-9]+" $tag | trimPrefix "v" -}}
{{- if $version -}}
{{- $part := splitList "." $version -}}
{{- $major := index $part 0 | atoi -}}
{{- if or (lt $major 27) (and (eq $major 27) (lt (index $part 1 | atoi) 3)) -}}
{{- fail (printf "bridgelink.image.tag %q is older than 27.3, the first BridgeLink release bridgelink.cluster.enabled can run. Set bridgelink.image.tag to 27.3.0 or later." $tag) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
A cluster's startup or readiness probe when the user sets none, given its timing as a dict. Pods
start one at a time only if a pod is not Ready before its server is, so a cluster always has both.
*/}}
{{- define "bridgelink.cluster.defaultProbe" -}}
{{- $command := list "java" "-XX:TieredStopAtLevel=1" "-XX:+UseSerialGC" "-XX:-UsePerfData" "-Xmx32m" "-cp" "/opt/bridgelink/bootstrap" "BridgeLinkHealthcheck" -}}
{{- toYaml (merge (dict "exec" (dict "command" $command) "timeoutSeconds" 5) .) -}}
{{- end }}

{{/*
How many seconds a cluster's pod keeps running before it is told to stop. A stopping BridgeLink
closes its ports at once, and Kubernetes takes a moment to stop sending new connections to the pod.
0 before Kubernetes 1.30, which has no built-in sleep turned on; the hardened image has no shell to
run one of its own.
*/}}
{{- define "bridgelink.cluster.stopWait" -}}
{{- ternary 10 0 (semverCompare ">=1.30-0" .Capabilities.KubeVersion.Version) -}}
{{- end }}

{{/*
The release's BridgeLink pods that have not finished, as JSON: {"names": [<string>...], "single":
<bool>}. "single" is true when one of them belongs to the one-pod Deployment, not the cluster.
*/}}
{{- define "bridgelink.cluster.livePods" -}}
{{- $selector := include "bridgelink.selectorLabels" . | fromYaml -}}
{{- $names := list -}}
{{- $single := false -}}
{{- range (lookup "v1" "Pod" .Release.Namespace "").items -}}
{{- $labels := .metadata.labels | default dict -}}
{{- $ours := not (has (dig "status" "phase" "" .) (list "Succeeded" "Failed")) -}}
{{- range $key, $value := $selector -}}
{{- if ne (get $labels $key) $value -}}{{- $ours = false -}}{{- end -}}
{{- end -}}
{{- if $ours -}}
{{- $names = append $names .metadata.name -}}
{{- range .metadata.ownerReferences -}}
{{- if eq .kind "ReplicaSet" -}}{{- $single = true -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- dict "names" $names "single" $single | toJson -}}
{{- end }}

{{/*
Fails an upgrade that would run two engines of different versions, or the old single pod beside the
cluster, on one database. A StatefulSet replaces pods one by one, so with a new image both versions
would run at once, and turning the cluster on starts it while the Deployment's pod still runs.

lookup finds nothing where there is no cluster to ask (helm template, Argo CD), so nothing is
checked there; the README says to do the same steps by hand. The new image is compared with the
StatefulSet's and not with the pods', which an admission webhook may have rewritten.
*/}}
{{- define "bridgelink.cluster.guardUpgrade" -}}
{{- if gt (int .Values.bridgelink.replicaCount) 0 -}}
{{- $pods := include "bridgelink.cluster.livePods" . | fromJson -}}
{{- $how := printf "First upgrade with bridgelink.replicaCount=0 and every other setting as it is now, wait until these pods are gone, then run this upgrade again: %s. See \"Running a cluster\" in the chart README." (join ", " $pods.names) -}}
{{- if $pods.single -}}
{{- fail (printf "the release's single BridgeLink pod is still running, and it must not run beside the cluster on one database. %s" $how) -}}
{{- end -}}
{{- if $pods.names -}}
{{- $new := include "bridgelink.image" . -}}
{{- $live := lookup "apps/v1" "StatefulSet" .Release.Namespace (printf "%s-bl" (include "bridgelink.fullname" .)) -}}
{{- range dig "spec" "template" "spec" "containers" list $live -}}
{{- if and (eq .name $.Chart.Name) (ne .image $new) -}}
{{- fail (printf "this upgrade changes the BridgeLink image from %s to %s while pods are running, and two versions must not run on one database. %s" .image $new $how) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
The server ID a SERVER_ID entry gives, read from its Secret or ConfigMap when it names one. Renders
nothing when it cannot be read. Takes (list $ <entry>).
*/}}
{{- define "bridgelink.cluster.resolveServerId" -}}
{{- $namespace := (index . 0).Release.Namespace -}}
{{- $entry := index . 1 -}}
{{- $from := $entry.valueFrom | default dict -}}
{{- if $from.secretKeyRef -}}
{{- dig "data" $from.secretKeyRef.key "" (lookup "v1" "Secret" $namespace $from.secretKeyRef.name) | b64dec | trim -}}
{{- else if $from.configMapKeyRef -}}
{{- dig "data" $from.configMapKeyRef.key "" (lookup "v1" "ConfigMap" $namespace $from.configMapKeyRef.name) | trim -}}
{{- else -}}
{{- include "bridgelink.envString" $entry.value | trim -}}
{{- end -}}
{{- end }}

{{/*
Fails an upgrade that would change a cluster's server ID by mistake: always when the values give no
ID, since the chart would then use the old shared one, and while pods run when they give another.
Turning the cluster on or off is covered too. A release that is one pod before and after is not:
bridgelink.serverId has always let it fall back to the old shared ID.

The Deployment is looked up first, so an upgrade of a one-pod release that has one does not read a
StatefulSet, which whoever runs it may have no right to do. As in bridgelink.cluster.guardUpgrade, lookup finds
nothing where there is no cluster to ask.
*/}}
{{- define "bridgelink.cluster.guardServerId" -}}
{{- if .Release.IsUpgrade -}}
{{- $name := printf "%s-bl" (include "bridgelink.fullname" .) -}}
{{- $live := lookup "apps/v1" "Deployment" .Release.Namespace $name -}}
{{- if and $live (not (include "bridgelink.cluster.enabled" .)) -}}
{{- $live = dict -}}
{{- else if not $live -}}
{{- $live = lookup "apps/v1" "StatefulSet" .Release.Namespace $name -}}
{{- end -}}
{{- $old := dict -}}
{{- range dig "spec" "template" "spec" "containers" list $live -}}
{{- if eq .name $.Chart.Name -}}
{{- $old = include "bridgelink.cluster.lastEnv" (list .env "SERVER_ID") | fromJson -}}
{{- end -}}
{{- end -}}
{{- $new := include "bridgelink.cluster.lastEnv" (list .Values.bridgelink.extraEnv "SERVER_ID") | fromJson -}}
{{- if not $new -}}
{{- $new = dict "name" "SERVER_ID" "value" .Values.bridgelink.environment.SERVER_ID -}}
{{- end -}}
{{- /* The same entry gives the same ID, so no Secret has to be read. */ -}}
{{- if and $old (not (deepEqual $old $new)) -}}
{{- $oldId := include "bridgelink.cluster.resolveServerId" (list $ $old) -}}
{{- if not (or $new.valueFrom (trim (include "bridgelink.envString" $new.value))) -}}
{{- if ne $oldId (include "bridgelink.legacyServerId" .) -}}
{{- /* An ID kept in a Secret is not printed, only where it is. */ -}}
{{- $where := $oldId | default "one the chart cannot read" -}}
{{- range $kind, $ref := pick ($old.valueFrom | default dict) "secretKeyRef" "configMapKeyRef" -}}
{{- $where = printf "the one in key %q of %s %q" $ref.key (trimSuffix "KeyRef" $kind | title) $ref.name -}}
{{- end -}}
{{- fail (printf "this upgrade sets no server ID, which would change the ID this release runs as to %s. BridgeLink licenses and queued messages belong to the ID. Set bridgelink.environment.SERVER_ID, or SERVER_ID in bridgelink.extraEnv, to the ID it has now: %s. See \"Server ID\" in the chart README." (include "bridgelink.legacyServerId" .) $where) -}}
{{- end -}}
{{- else -}}
{{- $newId := include "bridgelink.cluster.resolveServerId" (list $ $new) -}}
{{- if and $oldId $newId (ne $oldId $newId) -}}
{{- $pods := include "bridgelink.cluster.livePods" . | fromJson -}}
{{- if $pods.names -}}
{{- fail (printf "this upgrade changes the server ID (bridgelink.environment.SERVER_ID, or SERVER_ID in bridgelink.extraEnv) while pods are running, and the pods of a cluster must all run as one ID. If you did not mean to change it, set the ID the release has now. If you did, first upgrade with bridgelink.replicaCount=0 and every other setting as it is now, the server ID included, wait until these pods are gone, then run this upgrade again: %s. See \"Running a cluster\" in the chart README." (join ", " $pods.names)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end }}
