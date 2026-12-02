{{/*
================================================================================
common.cronwatcher — one watcher as a run-once CronJob.

Same secret/env/volume wiring as common.watcher, but the workload renders a
CronJob (plus a standalone cursor PVC) instead of a StatefulSet + Service, so
nothing is held between runs. The image must exit after one poll cycle: this
template renders RUN_ONCE=true, which every watcher image implements.

The cursor lives on its own PVC named <name>-data, not on a StatefulSet
volumeClaimTemplate (a CronJob has none). A fresh claim means the first run
re-scans once; the watchers' dedup gates bound that.

unit keys: all of common.watcher, plus
  schedule                 (required) CronJob schedule, e.g. every 10 minutes
  concurrencyPolicy        (optional) default Forbid — never two runs at once
  startingDeadlineSeconds  (optional) default 300
  backoffLimit             (optional) default 1
  activeDeadlineSeconds    (optional) default 900
  successfulJobsHistoryLimit / failedJobsHistoryLimit (optional) default 1
================================================================================
*/}}
{{- define "common.cronwatcher" -}}
{{- $root := .root -}}
{{- $unit := .unit -}}
{{- $name := $unit.name -}}
{{- $ns := include "common.namespace" (dict "root" $root) -}}
{{- $existingSecret := $unit.existingSecret | default $name -}}
{{- $githubAuth := true -}}
{{- if hasKey $unit "githubAuth" -}}{{- $githubAuth = $unit.githubAuth -}}{{- end -}}
{{- $storage := $unit.storage | default dict -}}
{{- $ku := $unit.kafkaUser | default dict -}}
{{- $schedule := required (printf "watcher.schedule is required for the CronJob mode (%s)" $name) $unit.schedule -}}
{{- $claim := printf "%s-data" $name -}}
---
apiVersion: batch/v1
kind: CronJob
metadata:
  name: {{ $name }}
  namespace: {{ $ns }}
  labels:
    app: {{ $name }}
    {{- include "common.labels" (dict "root" $root "name" $name) | nindent 4 }}
spec:
  schedule: {{ $schedule | quote }}
  concurrencyPolicy: {{ $unit.concurrencyPolicy | default "Forbid" }}
  startingDeadlineSeconds: {{ $unit.startingDeadlineSeconds | default 300 }}
  successfulJobsHistoryLimit: {{ $unit.successfulJobsHistoryLimit | default 1 }}
  failedJobsHistoryLimit: {{ $unit.failedJobsHistoryLimit | default 1 }}
  jobTemplate:
    spec:
      backoffLimit: {{ $unit.backoffLimit | default 1 }}
      activeDeadlineSeconds: {{ $unit.activeDeadlineSeconds | default 900 }}
      template:
        metadata:
          annotations:
            prometheus.io/path: /metrics
            prometheus.io/port: "9090"
            prometheus.io/scheme: http
            prometheus.io/scrape: "true"
          labels:
            app: {{ $name }}
            {{- include "common.selectorLabels" (dict "root" $root "name" $name) | nindent 12 }}
        spec:
          restartPolicy: Never
          securityContext:
            fsGroup: 65534
          {{- with $root.Values.affinity }}
          affinity:
            {{- toYaml . | nindent 12 }}
          {{- end }}
          containers:
            {{- include "common.watcherContainer" (dict "root" $root "unit" $unit "githubAuth" $githubAuth "existingSecret" $existingSecret "runOnce" true) | nindent 12 }}
          volumes:
            - name: datadir
              persistentVolumeClaim:
                claimName: {{ $claim }}
            - name: tmp
              {{- with $unit.tmpSizeLimit }}
              # Bounded so a runaway /tmp write fails THIS pod instead of
              # filling the node's root filesystem (an emptyDir is node-local).
              emptyDir:
                sizeLimit: {{ . }}
              {{- else }}
              emptyDir: {}
              {{- end }}
            {{- if $ku.enabled }}
            {{- $userName := $ku.userName | default (printf "%s-%s" $ns $name) }}
            {{- include "common.kafkaCertVolumes" (dict "clientSecret" ($ku.clientSecret | default $userName) "caCertSecret" ($ku.caCertSecret | default "my-cluster-cluster-ca-cert")) | nindent 12 }}
            {{- end }}
          {{- with $root.Values.image.pullSecrets }}
          imagePullSecrets:
            {{- toYaml . | nindent 12 }}
          {{- end }}
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: {{ $claim }}
  namespace: {{ $ns }}
  labels:
    app: {{ $name }}
    {{- include "common.labels" (dict "root" $root "name" $name) | nindent 4 }}
spec:
  accessModes: [ReadWriteOnce]
  {{- with $storage.storageClassName }}
  # Omitted when empty so the cluster's DEFAULT StorageClass is used.
  storageClassName: {{ . }}
  {{- end }}
  resources:
    requests:
      storage: {{ $storage.size | default "100Mi" }}
{{- end -}}
