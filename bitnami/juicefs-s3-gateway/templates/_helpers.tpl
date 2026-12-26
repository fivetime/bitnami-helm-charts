{{/*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/* vim: set filetype=mustache: */}}

{{/*
Return the proper JuiceFS gateway image name
*/}}
{{- define "juicefs-s3-gateway.image" -}}
{{ include "common.images.image" (dict "imageRoot" .Values.image "global" .Values.global) }}
{{- end -}}

{{/*
Return the proper Docker Image Registry Secret Names
*/}}
{{- define "juicefs-s3-gateway.imagePullSecrets" -}}
{{- include "common.images.renderPullSecrets" (dict "images" (list .Values.image) "context" $) -}}
{{- end -}}

{{/*
Return the credentials secret name (root S3 credentials + meta URL).
*/}}
{{- define "juicefs-s3-gateway.secretName" -}}
{{- if .Values.auth.existingSecret -}}
    {{- tpl .Values.auth.existingSecret $ -}}
{{- else -}}
    {{- printf "%s" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
Key inside the secret holding the S3 root access key.
*/}}
{{- define "juicefs-s3-gateway.rootUserKey" -}}
{{- if and .Values.auth.existingSecret .Values.auth.rootUserSecretKey -}}
    {{- tpl .Values.auth.rootUserSecretKey $ -}}
{{- else -}}
    {{- "root-user" -}}
{{- end -}}
{{- end -}}

{{/*
Key inside the secret holding the S3 root secret key.
*/}}
{{- define "juicefs-s3-gateway.rootPasswordKey" -}}
{{- if and .Values.auth.existingSecret .Values.auth.rootPasswordSecretKey -}}
    {{- tpl .Values.auth.rootPasswordSecretKey $ -}}
{{- else -}}
    {{- "root-password" -}}
{{- end -}}
{{- end -}}

{{/*
Key inside the secret holding the metadata engine URL.
*/}}
{{- define "juicefs-s3-gateway.metaUrlKey" -}}
{{- if and .Values.auth.existingSecret .Values.auth.metaUrlSecretKey -}}
    {{- tpl .Values.auth.metaUrlSecretKey $ -}}
{{- else -}}
    {{- "meta-url" -}}
{{- end -}}
{{- end -}}

{{/*
Return the name of the objects of the bucket administration API
*/}}
{{- define "juicefs-s3-gateway.admin.fullname" -}}
{{- printf "%s-admin" (include "common.names.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Return the name of the Secret with the token of the bucket administration API
*/}}
{{- define "juicefs-s3-gateway.admin.secretName" -}}
{{- if .Values.bucketAdmin.existingSecret -}}
    {{- tpl .Values.bucketAdmin.existingSecret $ -}}
{{- else -}}
    {{- include "juicefs-s3-gateway.admin.fullname" . -}}
{{- end -}}
{{- end -}}

{{/*
Return the name of the objects of the provisioning job
*/}}
{{- define "juicefs-s3-gateway.provisioning.fullname" -}}
{{- printf "%s-provisioning" (include "common.names.fullname" .) | trunc 54 | trimSuffix "-" -}}
{{- end -}}

{{/*
Return the name of the Secret with the keys of the object storage
*/}}
{{- define "juicefs-s3-gateway.provisioning.secretName" -}}
{{- if .Values.provisioning.format.existingSecret -}}
    {{- tpl .Values.provisioning.format.existingSecret $ -}}
{{- else -}}
    {{- include "juicefs-s3-gateway.provisioning.fullname" . -}}
{{- end -}}
{{- end -}}

{{/*
Return the name the volume is formatted with
*/}}
{{- define "juicefs-s3-gateway.volumeName" -}}
{{- default (include "common.names.fullname" .) .Values.provisioning.format.volumeName -}}
{{- end -}}

{{/*
Quote a value for the shell
{{ include "juicefs-s3-gateway.shellQuote" "value" }}
*/}}
{{- define "juicefs-s3-gateway.shellQuote" -}}
{{- printf "'%s'" (toString . | replace "'" "'\\''") -}}
{{- end -}}

{{/*
Environment that the gateway and the provisioning job have in common
*/}}
{{- define "juicefs-s3-gateway.commonEnv" -}}
- name: HOME
  value: /tmp
- name: META_URL
  valueFrom:
    secretKeyRef:
      name: {{ include "juicefs-s3-gateway.secretName" . }}
      key: {{ include "juicefs-s3-gateway.metaUrlKey" . }}
{{- if .Values.extraEnvVars }}
{{ include "common.tplvalues.render" (dict "value" .Values.extraEnvVars "context" $) }}
{{- end }}
{{- end -}}

{{/*
Extra sources of environment variables
*/}}
{{- define "juicefs-s3-gateway.envFrom" -}}
{{- if .Values.extraEnvVarsCM }}
- configMapRef:
    name: {{ include "common.tplvalues.render" (dict "value" .Values.extraEnvVarsCM "context" $) }}
{{- end }}
{{- if .Values.extraEnvVarsSecret }}
- secretRef:
    name: {{ include "common.tplvalues.render" (dict "value" .Values.extraEnvVarsSecret "context" $) }}
{{- end }}
{{- end -}}

{{/*
Volumes and mounts that the gateway and the provisioning job have in common
*/}}
{{- define "juicefs-s3-gateway.commonVolumes" -}}
- name: tmp
  emptyDir: {}
{{- if .Values.ceph.enabled }}
- name: ceph-config
  secret:
    secretName: {{ tpl .Values.ceph.existingSecret $ }}
{{- end }}
{{- if .Values.extraVolumes }}
{{ include "common.tplvalues.render" (dict "value" .Values.extraVolumes "context" $) }}
{{- end }}
{{- end -}}
{{- define "juicefs-s3-gateway.commonVolumeMounts" -}}
- name: tmp
  mountPath: /tmp
{{- if .Values.ceph.enabled }}
- name: ceph-config
  mountPath: {{ .Values.ceph.mountPath }}
  readOnly: true
{{- end }}
{{- if .Values.extraVolumeMounts }}
{{ include "common.tplvalues.render" (dict "value" .Values.extraVolumeMounts "context" $) }}
{{- end }}
{{- end -}}

{{/*
Arguments of the gateway
*/}}
{{- define "juicefs-s3-gateway.args" -}}
- gateway
- $(META_URL)
- {{ printf "0.0.0.0:%d" (int .Values.containerPorts.api) | quote }}
- {{ printf "--atime-mode=%s" .Values.atimeMode | quote }}
{{- if .Values.multiBuckets }}
- --multi-buckets
{{- end }}
{{- if .Values.metrics.enabled }}
- {{ printf "--metrics=0.0.0.0:%d" (int .Values.containerPorts.metrics) | quote }}
{{- end }}
{{- if .Values.cache.enabled }}
- {{ printf "--cache-dir=%s" .Values.cache.dir | quote }}
- {{ printf "--cache-size=%d" (int64 .Values.cache.size) | quote }}
{{- if .Values.cache.writeback }}
- --writeback
{{- end }}
{{- if .Values.cache.extraArgs }}
{{ include "common.tplvalues.render" (dict "value" .Values.cache.extraArgs "context" $) }}
{{- end }}
{{- else }}
- --cache-size=0
{{- end }}
{{- if .Values.tierAging.enabled }}
- {{ printf "--tier-demote-after=%v" .Values.tierAging.demoteAfter | quote }}
- {{ printf "--tier-scan-interval=%v" .Values.tierAging.scanInterval | quote }}
- {{ printf "--tier-cold=%d" (int .Values.tierAging.coldTier) | quote }}
- {{ printf "--tier-scan-rate=%d" (int64 .Values.tierAging.scanRate) | quote }}
- {{ printf "--tier-full-scan-interval=%v" .Values.tierAging.fullScanInterval | quote }}
{{- if .Values.tierAging.promote }}
- --tier-promote
{{- end }}
{{- end }}
{{- if .Values.bucketAdmin.enabled }}
- {{ printf "--bucket-admin-address=0.0.0.0:%d" (int .Values.containerPorts.admin) | quote }}
{{- end }}
{{- if .Values.extraArgs }}
{{ include "common.tplvalues.render" (dict "value" .Values.extraArgs "context" $) }}
{{- end }}
{{- end -}}

{{/*
Return the service account name.
*/}}
{{- define "juicefs-s3-gateway.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
    {{- default (include "common.names.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
    {{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{/*
Compile all warnings into a single message, and call fail.
*/}}
{{- define "juicefs-s3-gateway.validateValues" -}}
{{- $messages := list -}}
{{- $messages := append $messages (include "juicefs-s3-gateway.validateValues.auth" .) -}}
{{- $messages := append $messages (include "juicefs-s3-gateway.validateValues.atimeMode" .) -}}
{{- $messages := append $messages (include "juicefs-s3-gateway.validateValues.cache" .) -}}
{{- $messages := append $messages (include "juicefs-s3-gateway.validateValues.ceph" .) -}}
{{- $messages := append $messages (include "juicefs-s3-gateway.validateValues.provisioning" .) -}}
{{- $messages := without $messages "" -}}
{{- $message := join "\n" $messages -}}
{{- if $message -}}
{{-   printf "\nVALUES VALIDATION:\n%s" $message | fail -}}
{{- end -}}
{{- end -}}

{{/* Validate the credentials and the URL of the metadata engine */}}
{{- define "juicefs-s3-gateway.validateValues.auth" -}}
{{- if not .Values.auth.existingSecret -}}
{{- if not .Values.auth.metaUrl }}
juicefs-s3-gateway: auth.metaUrl
    The URL of the metadata engine is required. Set auth.metaUrl, e.g.
    "tikv://pd:2379/myjfs", or auth.existingSecret.
{{- end }}
{{- if lt (len (toString .Values.auth.rootUser)) 3 }}
juicefs-s3-gateway: auth.rootUser
    The S3 root access key needs at least 3 characters.
{{- end }}
{{- if and .Values.auth.rootPassword (lt (len (toString .Values.auth.rootPassword)) 8) }}
juicefs-s3-gateway: auth.rootPassword
    The S3 root secret key needs at least 8 characters.
{{- end }}
{{- end -}}
{{- end -}}

{{/* Validate the access time mode */}}
{{- define "juicefs-s3-gateway.validateValues.atimeMode" -}}
{{- if not (has .Values.atimeMode (list "noatime" "relatime" "strictatime")) -}}
juicefs-s3-gateway: atimeMode
    Allowed values are "noatime", "relatime" and "strictatime".
{{- else if and .Values.tierAging.enabled (eq .Values.atimeMode "noatime") -}}
juicefs-s3-gateway: atimeMode
    Tier aging needs the access time of the files. Use "relatime" or
    "strictatime".
{{- end -}}
{{- end -}}

{{/* Validate the volume of the cache */}}
{{- define "juicefs-s3-gateway.validateValues.cache" -}}
{{- if .Values.cache.enabled -}}
{{- if and .Values.cache.volume (contains ":" .Values.cache.dir) -}}
juicefs-s3-gateway: cache.volume
    It can only be mounted at a single directory. Mount several ones with
    extraVolumes and extraVolumeMounts.
{{- else if not (or .Values.cache.volume .Values.extraVolumeMounts) -}}
juicefs-s3-gateway: cache.volume
    The cache needs a volume. Set cache.volume, or mount cache.dir with
    extraVolumes and extraVolumeMounts.
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate the Ceph client configuration */}}
{{- define "juicefs-s3-gateway.validateValues.ceph" -}}
{{- if and .Values.ceph.enabled (not .Values.ceph.existingSecret) -}}
juicefs-s3-gateway: ceph.existingSecret
    A Secret with ceph.conf and the keyring is required when ceph.enabled.
{{- end -}}
{{- end -}}

{{/* Validate the provisioning of the volume */}}
{{- define "juicefs-s3-gateway.validateValues.provisioning" -}}
{{- if .Values.provisioning.enabled -}}
{{- if .Values.provisioning.format.enabled }}
{{- if not .Values.provisioning.format.bucket }}
juicefs-s3-gateway: provisioning.format.bucket
    The bucket is required to format the volume. If the volume exists already,
    you can set provisioning.format.enabled=false instead.
{{- end }}
{{- if not (regexMatch "^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$" (include "juicefs-s3-gateway.volumeName" .)) }}
juicefs-s3-gateway: provisioning.format.volumeName
    The name needs 3 to 63 lowercase letters, digits and hyphens.
{{- end }}
{{- end }}
{{- range .Values.provisioning.tiers }}
{{- if not (and (has (int .id) (list 0 1 2 3)) .storageClass) }}
juicefs-s3-gateway: provisioning.tiers
    Each tier needs an id from 0 to 3 and a storageClass.
{{- end }}
{{- end }}
{{- end -}}
{{- end -}}
