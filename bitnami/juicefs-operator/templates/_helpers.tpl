{{/*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/* vim: set filetype=mustache: */}}

{{/*
Return the proper operator image name
*/}}
{{- define "juicefs-operator.image" -}}
{{ include "common.images.image" (dict "imageRoot" .Values.image "global" .Values.global) }}
{{- end -}}

{{/*
Return the proper dashboard image name
*/}}
{{- define "juicefs-operator.dashboard.image" -}}
{{ include "common.images.image" (dict "imageRoot" .Values.dashboard.image "global" .Values.global) }}
{{- end -}}

{{/*
Return the proper Docker Image Registry Secret Names
*/}}
{{- define "juicefs-operator.imagePullSecrets" -}}
{{- include "common.images.renderPullSecrets" (dict "images" (list .Values.image .Values.dashboard.image) "context" $) -}}
{{- end -}}

{{/*
Return the name of the service account of the operator
*/}}
{{- define "juicefs-operator.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
    {{- default (include "common.names.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
    {{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{/*
Arguments of the operator
*/}}
{{- define "juicefs-operator.args" -}}
- {{ printf "--health-probe-bind-address=:%d" (int .Values.containerPorts.health) | quote }}
{{- if .Values.metrics.enabled }}
- {{ printf "--metrics-bind-address=:%d" (int .Values.containerPorts.metrics) | quote }}
- {{ printf "--metrics-secure=%t" .Values.metrics.secure | quote }}
{{- else }}
- --metrics-bind-address=0
{{- end }}
{{- if .Values.pprof.enabled }}
- {{ printf "--pprof-bind-address=:%d" (int .Values.containerPorts.pprof) | quote }}
{{- else }}
# The operator serves pprof unless it is told not to
- --pprof-bind-address=0
{{- end }}
- {{ printf "--zap-log-level=%v" .Values.logLevel | quote }}
- {{ printf "--zap-encoder=%s" .Values.logEncoder | quote }}
- {{ printf "--max-sync-concurrent-reconciles=%d" (int .Values.maxSyncConcurrentReconciles) | quote }}
- {{ printf "--max-warmup-concurrent-reconciles=%d" (int .Values.maxWarmupConcurrentReconciles) | quote }}
- {{ printf "--max-cg-concurrent-reconciles=%d" (int .Values.maxCgConcurrentReconciles) | quote }}
- {{ printf "--update-warmup-stats-interval=%v" .Values.updateWarmupStatsInterval | quote }}
- {{ printf "--cache-group-rebalance-idle-rate=%d" (int64 .Values.cacheGroupRebalanceIdleRate) | quote }}
- {{ printf "--k8s-client-qps=%v" .Values.k8sClientQPS | quote }}
- {{ printf "--k8s-client-burst=%d" (int .Values.k8sClientBurst) | quote }}
{{- if .Values.leaderElection.enabled }}
- --leader-elect
{{- end }}
{{- range .Values.watchNamespaces }}
- {{ printf "--watch-namespaces=%s" (tpl . $) | quote }}
{{- end }}
{{- if .Values.extraArgs }}
{{ include "common.tplvalues.render" (dict "value" .Values.extraArgs "context" $) }}
{{- end }}
{{- end -}}

{{/*
Return the name of the objects of the dashboard
*/}}
{{- define "juicefs-operator.dashboard.fullname" -}}
{{- printf "%s-dashboard" (include "common.names.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Return the name of the cluster-scoped objects of the dashboard
*/}}
{{- define "juicefs-operator.dashboard.fullname.namespace" -}}
{{- printf "%s-dashboard" (include "common.names.fullname.namespace" .) -}}
{{- end -}}

{{/*
Return the name of the service account of the dashboard
*/}}
{{- define "juicefs-operator.dashboard.serviceAccountName" -}}
{{- if .Values.dashboard.serviceAccount.create -}}
    {{- default (include "juicefs-operator.dashboard.fullname" .) .Values.dashboard.serviceAccount.name -}}
{{- else -}}
    {{- default "default" .Values.dashboard.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{/*
Return the name of the Secret with the credentials of the dashboard
*/}}
{{- define "juicefs-operator.dashboard.secretName" -}}
{{- if .Values.dashboard.auth.existingSecret -}}
    {{- tpl .Values.dashboard.auth.existingSecret . -}}
{{- else -}}
    {{- include "juicefs-operator.dashboard.fullname" . -}}
{{- end -}}
{{- end -}}

{{/*
Return the keys of the Secret with the credentials of the dashboard
*/}}
{{- define "juicefs-operator.dashboard.usernameKey" -}}
{{- ternary .Values.dashboard.auth.usernameSecretKey "username" (not (empty .Values.dashboard.auth.existingSecret)) -}}
{{- end -}}
{{- define "juicefs-operator.dashboard.passwordKey" -}}
{{- ternary .Values.dashboard.auth.passwordSecretKey "password" (not (empty .Values.dashboard.auth.existingSecret)) -}}
{{- end -}}

{{/*
Arguments of the dashboard
*/}}
{{- define "juicefs-operator.dashboard.args" -}}
- --static-dir=/dist
- {{ printf "--port=%d" (int .Values.dashboard.containerPorts.http) | quote }}
- {{ printf "--enable-manager=%t" .Values.dashboard.enableManager | quote }}
{{- if .Values.dashboard.leaderElection.enabled }}
- --leader-election
- {{ printf "--leader-election-namespace=%s" (default (include "common.names.namespace" .) .Values.dashboard.leaderElection.namespace) | quote }}
- {{ printf "--leader-election-lease-duration=%v" .Values.dashboard.leaderElection.leaseDuration | quote }}
{{- end }}
{{- if .Values.dashboard.extraArgs }}
{{ include "common.tplvalues.render" (dict "value" .Values.dashboard.extraArgs "context" $) }}
{{- end }}
{{- end -}}

{{/*
Compile all warnings into a single message, and call fail.
*/}}
{{- define "juicefs-operator.validateValues" -}}
{{- $messages := list -}}
{{- $messages := append $messages (include "juicefs-operator.validateValues.leaderElection" .) -}}
{{- $messages := append $messages (include "juicefs-operator.validateValues.dashboard.auth" .) -}}
{{- $messages := without $messages "" -}}
{{- $message := join "\n" $messages -}}
{{- if $message -}}
{{-   printf "\nVALUES VALIDATION:\n%s" $message | fail -}}
{{- end -}}
{{- end -}}

{{/* Validate the leader election */}}
{{- define "juicefs-operator.validateValues.leaderElection" -}}
{{- if and (gt (int .Values.replicaCount) 1) (not .Values.leaderElection.enabled) -}}
juicefs-operator: leaderElection.enabled
    Without leader election every replica would handle the same resources. Set
    leaderElection.enabled=true or replicaCount=1.
{{- end -}}
{{- end -}}

{{/* Validate the credentials of the dashboard */}}
{{- define "juicefs-operator.validateValues.dashboard.auth" -}}
{{- if and .Values.dashboard.enabled .Values.dashboard.auth.enabled (not .Values.dashboard.auth.existingSecret) (not .Values.dashboard.auth.username) -}}
juicefs-operator: dashboard.auth.username
    The dashboard does not ask for a password when the user is empty. Set
    dashboard.auth.username, or dashboard.auth.enabled=false.
{{- end -}}
{{- end -}}
