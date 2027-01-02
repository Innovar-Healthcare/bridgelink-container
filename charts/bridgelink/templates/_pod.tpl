{{/*
The BridgeLink pod, as a workload's `template`: the Deployment and, for a cluster, the StatefulSet
both include it, so the two cannot drift apart.
*/}}
{{- define "bridgelink.podTemplate" -}}
{{- $creds := include "bridgelink.credentials" . | fromJson -}}
{{- $cluster := include "bridgelink.cluster.enabled" . -}}
{{- $stopWait := include "bridgelink.cluster.stopWait" . | int -}}
metadata:
  labels:
    {{- include "bridgelink.selectorLabels" . | nindent 4 }}
    {{- /* The selector labels are fixed: a Deployment's selector cannot change after creation. */}}
    {{- with omit (.Values.bridgelink.podLabels | default dict) "app" "app.kubernetes.io/name" "app.kubernetes.io/instance" }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
  {{- /* Only the passwords BridgeLink reads: the bundled PostgreSQL's is not one of them. */}}
  {{- $passwords := omit $creds.data "postgres.password" }}
  {{- $annotations := omit (.Values.bridgelink.podAnnotations | default dict) "checksum/credentials" }}
  {{- if or $passwords $annotations }}
  annotations:
    {{- with $passwords }}
    # Restarts BridgeLink when a password in the chart's Secret changes: a variable read from a
    # Secret is set only when the container starts.
    checksum/credentials: {{ toJson . | sha256sum }}
    {{- end }}
    {{- with $annotations }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
  {{- end }}
spec:
  {{- /* Only when asked for, so a release that sets neither keeps an unchanged pod template. */}}
  {{- if or .Values.serviceAccount.create .Values.serviceAccount.name }}
  serviceAccountName: {{ include "bridgelink.serviceAccountName" . }}
  {{- end }}
  {{- if $cluster }}
  # Time for an MLLP or TCP Listener to finish the messages in hand: with message recovery off, one
  # cut short is not sent again. An HTTP Listener does not wait, so its senders must send again.
  # The wait before the pod is told to stop (preStop, below) counts towards this, so it is added.
  terminationGracePeriodSeconds: {{ add 120 $stopWait }}
  {{- end }}
  {{- with .Values.imagePullSecrets }}
  imagePullSecrets:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  # Restricted Pod Security Standard by default. fsGroup makes appdata writable by the BridgeLink
  # user on volumes that support it (emptyDir, EBS), which is what used to need a root init
  # container. See bridgelink.podSecurityContext in values.yaml.
  securityContext:
    {{- toYaml (merge (deepCopy (.Values.bridgelink.podSecurityContext | default dict)) (dict "runAsUser" .Values.bridgelink.runAsUser "runAsGroup" .Values.bridgelink.runAsGroup "fsGroup" .Values.bridgelink.runAsGroup)) | nindent 4 }}
  {{- if .Values.bridgelink.keystore.existingSecret }}
  initContainers:
    # Copies the keystore from the Secret into appdata on every start, so the Secret is the source
    # of truth. Copied rather than mounted because the server rewrites keystore.jks at startup,
    # which a read-only Secret mount would make fail.
    - name: keystore
      image: "{{ .Values.bridgelink.helperImage.repository }}:{{ .Values.bridgelink.helperImage.tag }}"
      imagePullPolicy: {{ .Values.bridgelink.helperImage.pullPolicy }}
      command: ["/bin/sh", "-ec"]
      args:
        - |
          umask 077
          cp /keystore/keystore.jks /appdata/.keystore.jks.tmp
          mv -f /appdata/.keystore.jks.tmp /appdata/keystore.jks
          echo "Copied keystore.jks from Secret {{ .Values.bridgelink.keystore.existingSecret }} into appdata."
      {{- with .Values.bridgelink.containerSecurityContext }}
      securityContext:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      volumeMounts:
        - name: keystore
          mountPath: /keystore
          readOnly: true
        - name: appdata
          mountPath: /appdata
  {{- end }}
  containers:
    - name: {{ .Chart.Name }}
      image: "{{ include "bridgelink.image" . }}"
      imagePullPolicy: {{ .Values.bridgelink.image.pullPolicy }}
      {{- with .Values.bridgelink.containerSecurityContext }}
      securityContext:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      ports:
        - name: https
          containerPort: 8443
          protocol: TCP
        - name: http
          containerPort: 8080
          protocol: TCP
        {{- range .Values.bridgelink.extraPorts }}
        - name: {{ .name }}
          containerPort: {{ .containerPort }}
          protocol: {{ .protocol | default "TCP" }}
        {{- end }}
        {{- if .Values.bridgelink.metrics.enabled }}
        - name: metrics
          containerPort: {{ .Values.bridgelink.metrics.port }}
          protocol: TCP
        {{- end }}
      volumeMounts:
        - name: appdata
          mountPath: /opt/bridgelink/appdata
        {{- with .Values.bridgelink.extraVolumeMounts }}
        {{- toYaml . | nindent 8 }}
        {{- end }}
      env:
        {{- /* An extraEnv entry replaces any variable of the same name the chart would set. */}}
        {{- $extra := list }}
        {{- range .Values.bridgelink.extraEnv }}
        {{- $extra = append $extra .name }}
        {{- end }}
        {{- /* Not even evaluated when overridden: the helper fails when it finds no URL. */}}
        {{- if not (has "MP_DATABASE_URL" $extra) }}
        {{- with include "bridgelink.databaseUrl" . }}
        - name: MP_DATABASE_URL
          value: {{ . | quote }}
        {{- end }}
        {{- end }}
        {{- with include "bridgelink.databaseUsername" . }}
        {{- if not (has "MP_DATABASE_USERNAME" $extra) }}
        - name: MP_DATABASE_USERNAME
          value: {{ . | quote }}
        {{- end }}
        {{- end }}
        {{- /* Passwords always come from a Secret; see bridgelink.credentials for which one. */}}
        {{- range $name := list "MP_DATABASE_PASSWORD" "MP_KEYSTORE_STOREPASS" "MP_KEYSTORE_KEYPASS" }}
        {{- with index $creds.env $name }}
        {{- include "bridgelink.credentialEnv" (list $name .) | nindent 8 }}
        {{- end }}
        {{- end }}
        {{- $skip := concat $extra (list "MP_DATABASE_URL" "MP_DATABASE_USERNAME" "MP_DATABASE_PASSWORD" "MP_KEYSTORE_STOREPASS" "MP_KEYSTORE_KEYPASS") }}
        {{- $metrics := .Values.bridgelink.metrics }}
        {{- if $metrics.enabled }}
        {{- /* The scrape token, like the passwords, only ever from a Secret: a plain value in
        environment is never rendered beside it. */}}
        {{- if and $metrics.tokenRequired (not (has "MP_METRICS_EXPORTER_TOKEN" $extra)) }}
        {{- include "bridgelink.credentialEnv" (list "MP_METRICS_EXPORTER_TOKEN" (dict "secret" $metrics.token.existingSecret "key" $metrics.token.key)) | nindent 8 }}
        {{- end }}
        {{- $skip = append $skip "MP_METRICS_EXPORTER_TOKEN" }}
        {{- end }}
        {{- /* SERVER_ID goes back in resolved, so it keeps its sorted position and an upgrade
        that does not set it renders the same pod template as before. Not evaluated when
        extraEnv supplies it: the helper fails a new install that has no ID. */}}
        {{- $env := omit .Values.bridgelink.environment "SERVER_ID" "MP_VMOPTIONS" }}
        {{- if not (has "SERVER_ID" $extra) }}
        {{- $_ := set $env "SERVER_ID" (include "bridgelink.serverId" .) }}
        {{- end }}
        {{- /* MP_VMOPTIONS goes back with the heap worked out from the memory limit. */}}
        {{- if not (has "MP_VMOPTIONS" $extra) }}
        {{- with include "bridgelink.vmoptions" . }}
        {{- $_ := set $env "MP_VMOPTIONS" . }}
        {{- end }}
        {{- end }}
        {{- /* The metrics settings replace an environment key of the same name; extraEnv still wins. */}}
        {{- if $metrics.enabled }}
        {{- $set := dict "MP_METRICS_EXPORTER_ENABLED" "true" "MP_METRICS_EXPORTER_PORT" (toString $metrics.port) }}
        {{- if not $metrics.tokenRequired }}
        {{- $_ := set $set "MP_METRICS_EXPORTER_TOKEN_REQUIRED" "false" }}
        {{- else }}
        {{- /* Required is the plugin's default; tokenRequired decides it, not environment. */}}
        {{- $_ := unset $env "MP_METRICS_EXPORTER_TOKEN_REQUIRED" }}
        {{- end }}
        {{- range $key, $value := $set }}
        {{- if not (has $key $extra) }}
        {{- $_ := set $env $key $value }}
        {{- end }}
        {{- end }}
        {{- end }}
        {{- /* What every pod of a cluster must share, and message recovery off unless asked for.
        bridgelink.cluster.validate has already refused an unsafe value of the user's. */}}
        {{- if $cluster }}
        {{- $set := include "bridgelink.cluster.sharedEnv" . | fromJson }}
        {{- $_ := set $set "MP_SERVER_MESSAGERECOVERY_ENABLED" (include "bridgelink.cluster.recovery" .) }}
        {{- /* Without it a pod whose database is down stays in the Service. A value of the user's wins. */}}
        {{- $_ := set $set "BL_HEALTH_ALWAYS_STATUS" ((include "bridgelink.cluster.userEnv" (list . "BL_HEALTH_ALWAYS_STATUS") | fromJson).value | default "true") }}
        {{- range $key, $value := $set }}
        {{- if not (has $key $extra) }}
        {{- $_ := set $env $key $value }}
        {{- end }}
        {{- end }}
        {{- end }}
        {{- /* Keys resolved above are skipped here to avoid duplicates. */}}
        {{- range $key, $value := $env }}
        {{- if not (has $key $skip) }}
        - name: {{ $key }}
          value: {{ $value | quote }}
        {{- end }}
        {{- end }}
        {{- with .Values.bridgelink.extraEnv }}
        {{- toYaml . | nindent 8 }}
        {{- end }}
      resources:
        {{- toYaml .Values.bridgelink.resources | nindent 8 }}
      {{- if .Values.bridgelink.startupProbe }}
      startupProbe:
        {{- toYaml .Values.bridgelink.startupProbe | nindent 8 }}
      {{- else if $cluster }}
      startupProbe:
        {{- include "bridgelink.cluster.defaultProbe" (dict "periodSeconds" 10 "failureThreshold" 30) | nindent 8 }}
      {{- end }}
      {{- if .Values.bridgelink.livenessProbe }}
      livenessProbe:
        {{- toYaml .Values.bridgelink.livenessProbe | nindent 8 }}
      {{- end }}
      {{- if .Values.bridgelink.readinessProbe }}
      readinessProbe:
        {{- toYaml .Values.bridgelink.readinessProbe | nindent 8 }}
      {{- else if $cluster }}
      readinessProbe:
        {{- include "bridgelink.cluster.defaultProbe" (dict "periodSeconds" 15 "failureThreshold" 3) | nindent 8 }}
      {{- end }}
      {{- if and $cluster $stopWait }}
      # Keeps the ports open while Kubernetes stops sending new connections to this pod.
      lifecycle:
        preStop:
          sleep:
            seconds: {{ $stopWait }}
      {{- end }}
  volumes:
    {{- if $cluster }}
    # Each pod has an appdata of its own, and nothing in it is lost with the pod: keystore.jks is
    # copied in from the Secret at every start.
    {{- else }}
    # appdata holds keystore.jks, which carries the data-encryption key. On an emptyDir it is lost,
    # and with it every encrypted message, whenever the pod is replaced.
    {{- end }}
    - name: appdata
      {{- if and .Values.bridgelink.persistence.enabled (not $cluster) }}
      persistentVolumeClaim:
        claimName: {{ .Values.bridgelink.persistence.existingClaim | default (printf "%s-appdata" (include "bridgelink.fullname" .)) }}
      {{- else }}
      emptyDir: {}
      {{- end }}
    {{- with .Values.bridgelink.keystore.existingSecret }}
    - name: keystore
      secret:
        secretName: {{ . }}
        items:
          - key: keystore.jks
            path: keystore.jks
    {{- end }}
    {{- with .Values.bridgelink.extraVolumes }}
    {{- toYaml . | nindent 4 }}
    {{- end }}
  {{- with .Values.bridgelink.nodeSelector }}
  nodeSelector:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with .Values.bridgelink.affinity }}
  affinity:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with .Values.bridgelink.tolerations }}
  tolerations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
{{- end }}
