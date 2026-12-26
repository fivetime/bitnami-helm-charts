{{- /*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/*
Return the proper geoipupdate image name
*/}}
{{- define "geoip-database.update.image" -}}
{{- include "common.images.image" (dict "imageRoot" .Values.update.image "global" .Values.global) -}}
{{- end -}}

{{/*
Return the proper kubectl image name
*/}}
{{- define "geoip-database.kubectl.image" -}}
{{- include "common.images.image" (dict "imageRoot" .Values.kubectl.image "global" .Values.global) -}}
{{- end -}}

{{/*
Return the proper Docker Image Registry Secret Names
*/}}
{{- define "geoip-database.imagePullSecrets" -}}
{{- $images := list .Values.update.image -}}
{{- if .Values.hashConfigMap.enabled -}}
{{- $images = append $images .Values.kubectl.image -}}
{{- end -}}
{{- include "common.images.renderPullSecrets" (dict "images" $images "context" $) -}}
{{- end -}}

{{/*
Create the name of the service account to use
*/}}
{{- define "geoip-database.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (include "common.names.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
{{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{/*
Name of the secret with the credentials of the data source
*/}}
{{- define "geoip-database.secretName" -}}
{{- if .Values.source.existingSecret -}}
{{- tpl .Values.source.existingSecret . -}}
{{- else -}}
{{- printf "%s-credentials" (include "common.names.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{/*
Return true if the chart has to create that secret. A public GitHub repository needs none.
*/}}
{{- define "geoip-database.createSecret" -}}
{{- if and (not .Values.source.existingSecret) (or (eq .Values.source.type "maxmind") .Values.source.github.token) -}}
true
{{- end -}}
{{- end -}}

{{/*
Name of the PVC with the databases
*/}}
{{- define "geoip-database.claimName" -}}
{{- if .Values.persistence.existingClaim -}}
{{- tpl .Values.persistence.existingClaim . -}}
{{- else -}}
{{- printf "%s-data" (include "common.names.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{/*
Name of the ConfigMap with the hash of the databases
*/}}
{{- define "geoip-database.hashConfigMapName" -}}
{{- if .Values.hashConfigMap.name -}}
{{- tpl .Values.hashConfigMap.name . -}}
{{- else -}}
{{- printf "%s-hash" (include "common.names.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{/*
Validate the values that would only fail later, in the update job
*/}}
{{- define "geoip-database.validateValues" -}}
{{- $messages := list -}}
{{- $messages = append $messages (include "geoip-database.validateValues.source" .) -}}
{{- $messages = append $messages (include "geoip-database.validateValues.editionIds" .) -}}
{{- $messages = without $messages "" -}}
{{- $message := join "\n" $messages -}}
{{- if $message -}}
{{- printf "\nVALUES VALIDATION:\n%s" $message | fail -}}
{{- end -}}
{{- end -}}

{{- define "geoip-database.validateValues.source" -}}
{{- $source := .Values.source -}}
{{- if not (has $source.type (list "maxmind" "github")) -}}
geoip-database: source.type
    `{{ $source.type }}` is not a data source. Use `maxmind` or `github`.
{{- else if and (eq $source.type "maxmind") (not $source.existingSecret) (not (and $source.maxmind.accountId $source.maxmind.licenseKey)) -}}
geoip-database: source.maxmind
    MaxMind needs an account. Set source.maxmind.accountId and source.maxmind.licenseKey, or
    source.existingSecret.
{{- else if eq $source.type "github" -}}
{{- if not $source.github.owner -}}
geoip-database: source.github.owner
    Set the owner of the GitHub repository that relays the databases.
{{- else if hasSuffix "maxmind/geoipupdate" .Values.update.image.repository -}}
geoip-database: update.image
    maxmind/geoipupdate cannot download from GitHub. Set update.image to the image of the relay.
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "geoip-database.validateValues.editionIds" -}}
{{- if not .Values.databases.editionIds -}}
geoip-database: databases.editionIds
    Set at least one database to download.
{{- end -}}
{{- end -}}

{{/*
Spec shared by the scheduled job and the one of the installation.
Usage: {{ include "geoip-database.update.jobSpec" (dict "component" "geoip-update" "context" $) }}
*/}}
{{- define "geoip-database.update.jobSpec" -}}
{{- $update := .context.Values.update -}}
{{- $podLabels := include "common.tplvalues.merge" (dict "values" (list $update.podLabels .context.Values.commonLabels) "context" .context) -}}
{{- $podAnnotations := include "common.tplvalues.merge" (dict "values" (list $update.podAnnotations .context.Values.commonAnnotations) "context" .context) | fromYaml -}}
{{- if not (has (toString $update.ttlSecondsAfterFinished) (list "" "<nil>")) }}
ttlSecondsAfterFinished: {{ $update.ttlSecondsAfterFinished }}
{{- end }}
backoffLimit: {{ $update.backoffLimit }}
template:
  metadata:
    labels: {{- include "common.labels.standard" (dict "customLabels" $podLabels "context" .context) | nindent 6 }}
      app.kubernetes.io/component: {{ .component }}
    {{- if $podAnnotations }}
    annotations: {{- toYaml $podAnnotations | nindent 6 }}
    {{- end }}
  spec: {{- include "geoip-database.update.podSpec" .context | nindent 4 }}
{{- end -}}

{{/*
With the hash enabled the download is an init container, so that the hash is only computed once
all the databases are in place.
*/}}
{{- define "geoip-database.update.podSpec" -}}
{{- include "geoip-database.imagePullSecrets" . }}
serviceAccountName: {{ include "geoip-database.serviceAccountName" . }}
automountServiceAccountToken: {{ and .Values.hashConfigMap.enabled .Values.update.automountServiceAccountToken }}
restartPolicy: {{ .Values.update.restartPolicy }}
{{- if .Values.update.hostAliases }}
hostAliases: {{- include "common.tplvalues.render" (dict "value" .Values.update.hostAliases "context" $) | nindent 2 }}
{{- end }}
{{- if .Values.update.affinity }}
affinity: {{- include "common.tplvalues.render" (dict "value" .Values.update.affinity "context" $) | nindent 2 }}
{{- end }}
{{- if .Values.update.nodeSelector }}
nodeSelector: {{- include "common.tplvalues.render" (dict "value" .Values.update.nodeSelector "context" $) | nindent 2 }}
{{- end }}
{{- if .Values.update.tolerations }}
tolerations: {{- include "common.tplvalues.render" (dict "value" .Values.update.tolerations "context" $) | nindent 2 }}
{{- end }}
{{- if .Values.update.topologySpreadConstraints }}
topologySpreadConstraints: {{- include "common.tplvalues.render" (dict "value" .Values.update.topologySpreadConstraints "context" $) | nindent 2 }}
{{- end }}
{{- if .Values.update.priorityClassName }}
priorityClassName: {{ .Values.update.priorityClassName | quote }}
{{- end }}
{{- if .Values.update.schedulerName }}
schedulerName: {{ .Values.update.schedulerName | quote }}
{{- end }}
{{- if .Values.update.terminationGracePeriodSeconds }}
terminationGracePeriodSeconds: {{ .Values.update.terminationGracePeriodSeconds }}
{{- end }}
{{- if .Values.update.podSecurityContext.enabled }}
securityContext: {{- include "common.compatibility.renderSecurityContext" (dict "secContext" .Values.update.podSecurityContext "context" $) | nindent 2 }}
{{- end }}
{{- if .Values.hashConfigMap.enabled }}
initContainers:
  {{- include "geoip-database.update.downloadContainer" . | nindent 2 }}
containers:
  {{- include "geoip-database.update.hashContainer" . | nindent 2 }}
{{- else }}
containers:
  {{- include "geoip-database.update.downloadContainer" . | nindent 2 }}
{{- end }}
volumes:
  - name: geoip-data
    persistentVolumeClaim:
      claimName: {{ include "geoip-database.claimName" . }}
  - name: empty-dir
    emptyDir: {}
  {{- if .Values.update.extraVolumes }}
  {{- include "common.tplvalues.render" (dict "value" .Values.update.extraVolumes "context" $) | nindent 2 }}
  {{- end }}
{{- end -}}

{{/*
Container that downloads the databases
*/}}
{{- define "geoip-database.update.downloadContainer" -}}
- name: geoip-download
  image: {{ include "geoip-database.update.image" . }}
  imagePullPolicy: {{ .Values.update.image.pullPolicy | quote }}
  {{- if .Values.update.containerSecurityContext.enabled }}
  securityContext: {{- include "common.compatibility.renderSecurityContext" (dict "secContext" .Values.update.containerSecurityContext "context" $) | nindent 4 }}
  {{- end }}
  {{- if .Values.update.command }}
  command: {{- include "common.tplvalues.render" (dict "value" .Values.update.command "context" $) | nindent 4 }}
  {{- end }}
  {{- if .Values.update.args }}
  args: {{- include "common.tplvalues.render" (dict "value" .Values.update.args "context" $) | nindent 4 }}
  {{- end }}
  env:
    - name: GEOIPUPDATE_DB_DIR
      value: {{ .Values.persistence.mountPath | quote }}
    - name: GEOIPUPDATE_EDITION_IDS
      value: {{ join " " .Values.databases.editionIds | quote }}
    {{- if .Values.databases.preserveFileTimes }}
    - name: GEOIPUPDATE_PRESERVE_FILE_TIMES
      value: "1"
    {{- end }}
    {{- if .Values.update.verbose }}
    - name: GEOIPUPDATE_VERBOSE
      value: "1"
    {{- end }}
    {{- if eq .Values.source.type "github" }}
    - name: GITHUB_OWNER
      value: {{ .Values.source.github.owner | quote }}
    - name: GITHUB_REPO
      value: {{ .Values.source.github.repo | quote }}
    {{- if or .Values.source.existingSecret .Values.source.github.token }}
    - name: GITHUB_TOKEN
      valueFrom:
        secretKeyRef:
          name: {{ include "geoip-database.secretName" . }}
          key: {{ ternary .Values.source.existingSecretGithubTokenKey "github-token" (not (empty .Values.source.existingSecret)) }}
    {{- end }}
    {{- else }}
    - name: GEOIPUPDATE_ACCOUNT_ID
      valueFrom:
        secretKeyRef:
          name: {{ include "geoip-database.secretName" . }}
          key: {{ ternary .Values.source.existingSecretAccountIdKey "account-id" (not (empty .Values.source.existingSecret)) }}
    - name: GEOIPUPDATE_LICENSE_KEY
      valueFrom:
        secretKeyRef:
          name: {{ include "geoip-database.secretName" . }}
          key: {{ ternary .Values.source.existingSecretLicenseKeyKey "license-key" (not (empty .Values.source.existingSecret)) }}
    {{- if .Values.source.maxmind.host }}
    - name: GEOIPUPDATE_HOST
      value: {{ .Values.source.maxmind.host | quote }}
    {{- end }}
    {{- if .Values.source.maxmind.proxy }}
    - name: GEOIPUPDATE_PROXY
      value: {{ .Values.source.maxmind.proxy | quote }}
    {{- if or .Values.source.existingSecret .Values.source.maxmind.proxyUserPassword }}
    - name: GEOIPUPDATE_PROXY_USER_PASSWORD
      valueFrom:
        secretKeyRef:
          name: {{ include "geoip-database.secretName" . }}
          key: {{ ternary .Values.source.existingSecretProxyUserPasswordKey "proxy-user-password" (not (empty .Values.source.existingSecret)) }}
          {{- if .Values.source.existingSecret }}
          optional: true
          {{- end }}
    {{- end }}
    {{- end }}
    {{- end }}
    {{- if .Values.update.extraEnvVars }}
    {{- include "common.tplvalues.render" (dict "value" .Values.update.extraEnvVars "context" $) | nindent 4 }}
    {{- end }}
  {{- if or .Values.update.extraEnvVarsCM .Values.update.extraEnvVarsSecret }}
  envFrom:
    {{- if .Values.update.extraEnvVarsCM }}
    - configMapRef:
        name: {{ include "common.tplvalues.render" (dict "value" .Values.update.extraEnvVarsCM "context" $) }}
    {{- end }}
    {{- if .Values.update.extraEnvVarsSecret }}
    - secretRef:
        name: {{ include "common.tplvalues.render" (dict "value" .Values.update.extraEnvVarsSecret "context" $) }}
    {{- end }}
  {{- end }}
  {{- if .Values.update.resources }}
  resources: {{- toYaml .Values.update.resources | nindent 4 }}
  {{- else if ne .Values.update.resourcesPreset "none" }}
  resources: {{- include "common.resources.preset" (dict "type" .Values.update.resourcesPreset) | nindent 4 }}
  {{- end }}
  volumeMounts:
    - name: geoip-data
      mountPath: {{ .Values.persistence.mountPath }}
    - name: empty-dir
      mountPath: /tmp
      subPath: tmp-dir
    {{- if .Values.update.extraVolumeMounts }}
    {{- include "common.tplvalues.render" (dict "value" .Values.update.extraVolumeMounts "context" $) | nindent 4 }}
    {{- end }}
{{- end -}}

{{/*
Container that writes the hash of the databases to the ConfigMap
*/}}
{{- define "geoip-database.update.hashContainer" -}}
- name: hash-update
  image: {{ include "geoip-database.kubectl.image" . }}
  imagePullPolicy: {{ .Values.kubectl.image.pullPolicy | quote }}
  {{- if .Values.kubectl.containerSecurityContext.enabled }}
  securityContext: {{- include "common.compatibility.renderSecurityContext" (dict "secContext" .Values.kubectl.containerSecurityContext "context" $) | nindent 4 }}
  {{- end }}
  command:
    - /bin/bash
    - -ec
    - |
      set -o pipefail
      # One hash for all the files: it changes when any of them does
      files="$(find "$GEOIP_DIR" -name '*.mmdb' -type f)"
      if [[ -z "$files" ]]; then
        echo "ERROR: no .mmdb files in $GEOIP_DIR" >&2
        exit 1
      fi
      hash="$(find "$GEOIP_DIR" -name '*.mmdb' -type f -exec sha256sum {} + | sort | sha256sum | cut -c 1-16)"
      kubectl patch configmap "$CONFIGMAP_NAME" --namespace "$NAMESPACE" --type merge \
        --patch "{\"data\":{\"hash\":\"${hash}\",\"updatedAt\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\"}}"
      echo "Hash of the databases: ${hash}"
  env:
    - name: GEOIP_DIR
      value: {{ .Values.persistence.mountPath | quote }}
    - name: CONFIGMAP_NAME
      value: {{ include "geoip-database.hashConfigMapName" . | quote }}
    - name: NAMESPACE
      value: {{ include "common.names.namespace" . | quote }}
  {{- if .Values.kubectl.resources }}
  resources: {{- toYaml .Values.kubectl.resources | nindent 4 }}
  {{- else if ne .Values.kubectl.resourcesPreset "none" }}
  resources: {{- include "common.resources.preset" (dict "type" .Values.kubectl.resourcesPreset) | nindent 4 }}
  {{- end }}
  volumeMounts:
    - name: geoip-data
      mountPath: {{ .Values.persistence.mountPath }}
      readOnly: true
    - name: empty-dir
      mountPath: /tmp
      subPath: tmp-dir
{{- end -}}
