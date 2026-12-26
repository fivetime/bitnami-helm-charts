{{/*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/* Return the proper image name */}}
{{- define "ceph-consumer.image" -}}
{{- include "common.images.image" (dict "imageRoot" .Values.image "global" .Values.global) -}}
{{- end -}}

{{/* Return the proper Docker Image Registry Secret Names */}}
{{- define "ceph-consumer.imagePullSecrets" -}}
{{- include "common.images.renderPullSecrets" (dict "images" (list .Values.image) "context" .) -}}
{{- end -}}

{{/* Name of the CronJob, at most 52 characters because Kubernetes adds a suffix for the jobs */}}
{{- define "ceph-consumer.cronjobName" -}}
{{- include "common.names.fullname" . | trunc 52 | trimSuffix "-" -}}
{{- end -}}

{{/* Create the name of the service account to use */}}
{{- define "ceph-consumer.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (include "common.names.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
{{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{/* Name of the Secret with the kubeconfig of the provider cluster */}}
{{- define "ceph-consumer.provider.secretName" -}}
{{- if .Values.provider.existingSecret -}}
{{- tpl .Values.provider.existingSecret . -}}
{{- else -}}
{{- printf "%s-provider" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/* Key of the kubeconfig in the Secret */}}
{{- define "ceph-consumer.provider.secretKey" -}}
{{- ternary .Values.provider.existingSecretKey "kubeconfig" (not (empty .Values.provider.existingSecret)) -}}
{{- end -}}

{{/*
Name of the ClusterRole. The namespace keeps releases with the same name apart
*/}}
{{- define "ceph-consumer.clusterRoleName" -}}
{{- include "common.names.fullname.namespace" . | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Annotations of an object: the given ones and the common ones
Usage: include "ceph-consumer.annotations" (dict "annotations" (list ...) "context" $)
*/}}
{{- define "ceph-consumer.annotations" -}}
{{- $annotations := include "common.tplvalues.merge" (dict "values" (append .annotations .context.Values.commonAnnotations) "context" .context) | fromYaml -}}
{{- with $annotations }}
annotations: {{- toYaml . | nindent 2 }}
{{- end }}
{{- end -}}

{{/* Configuration of the synchronization */}}
{{- define "ceph-consumer.config" -}}
{{- $classes := .Values.storageClassSync -}}
provider:
  namespace: {{ .Values.provider.namespace | quote }}
  healthcheckerSecret: {{ .Values.provider.healthcheckerSecret | quote }}
consumer:
  namespace: {{ include "common.names.namespace" . | quote }}
  managedBy: {{ include "common.names.fullname" . | quote }}
storageClassSync:
  enabled: {{ $classes.enabled }}
  driverNamePrefix: {{ default (include "common.names.namespace" .) $classes.driverNamePrefix | quote }}
  defaultStorageClass: {{ $classes.defaultStorageClass | quote }}
  rbd:
    enabled: {{ $classes.rbd.enabled }}
  cephfs:
    enabled: {{ $classes.cephfs.enabled }}
  excludeLabel: {{ $classes.excludeLabel | quote }}
  excludePatterns: {{ $classes.excludePatterns | toJson }}
  includePatterns: {{ $classes.includePatterns | toJson }}
{{- end -}}

{{/* Compile all warnings into a single message, and call fail */}}
{{- define "ceph-consumer.validateValues" -}}
{{- $messages := list -}}
{{- $messages := append $messages (include "ceph-consumer.validateValues.provider" .) -}}
{{- $messages := append $messages (include "ceph-consumer.validateValues.logLevel" .) -}}
{{- $messages := without $messages "" -}}
{{- if $messages -}}
{{- printf "\nVALUES VALIDATION:\n%s" (join "\n" $messages) | fail -}}
{{- end -}}
{{- end -}}

{{/* Validate the access to the provider cluster */}}
{{- define "ceph-consumer.validateValues.provider" -}}
{{- if .Values.provider.existingSecret -}}
{{- else if not .Values.provider.kubeconfig }}
ceph-consumer: provider
    Set `provider.existingSecret` or `provider.kubeconfig` to connect to the
    Kubernetes cluster that runs Ceph.
{{- else if not (hasKey (.Values.provider.kubeconfig | toString | fromYaml) "clusters") }}
ceph-consumer: provider.kubeconfig
    This is not a kubeconfig. Set the plain text, not the base64 encoded one,
    for example with `--set-file provider.kubeconfig=FILE`.
{{- end -}}
{{- end -}}

{{/* Validate the log level */}}
{{- define "ceph-consumer.validateValues.logLevel" -}}
{{- if not (has .Values.logLevel (list "DEBUG" "INFO" "WARNING" "ERROR")) }}
ceph-consumer: logLevel
    Allowed values: DEBUG, INFO, WARNING and ERROR.
{{- end -}}
{{- end -}}
