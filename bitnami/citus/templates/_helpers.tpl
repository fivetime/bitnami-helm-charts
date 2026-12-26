{{/*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/*
Return the Coordinator fullname
*/}}
{{- define "citus.coordinator.fullname" -}}
{{- printf "%s-coordinator" (include "common.names.fullname" .) -}}
{{- end -}}

{{/*
Return the Worker fullname
*/}}
{{- define "citus.worker.fullname" -}}
{{- printf "%s-worker" (include "common.names.fullname" .) -}}
{{- end -}}

{{/*
Return the Coordinator headless service name
*/}}
{{- define "citus.coordinator.svcHeadless" -}}
{{- printf "%s-coordinator-hl" (include "common.names.fullname" .) -}}
{{- end -}}

{{/*
Return the Worker headless service name
*/}}
{{- define "citus.worker.svcHeadless" -}}
{{- printf "%s-worker-hl" (include "common.names.fullname" .) -}}
{{- end -}}

{{/*
Return the FQDN of the coordinator pod. Used instead of the coordinator service so that the
address (and its port, the container port) stays the same whatever the service settings are.
*/}}
{{- define "citus.coordinator.host" -}}
{{- printf "%s-0.%s.%s.svc.%s" (include "citus.coordinator.fullname" .) (include "citus.coordinator.svcHeadless" .) (include "common.names.namespace" .) .Values.clusterDomain -}}
{{- end -}}

{{/*
Return the proper Citus image name
*/}}
{{- define "citus.image" -}}
{{- include "common.images.image" (dict "imageRoot" .Values.image "global" .Values.global) -}}
{{- end -}}

{{/*
Return the proper metrics image name
*/}}
{{- define "citus.metrics.image" -}}
{{- include "common.images.image" (dict "imageRoot" .Values.metrics.image "global" .Values.global) -}}
{{- end -}}

{{/*
Return the proper backup image name
*/}}
{{- define "citus.backup.image" -}}
{{- include "common.images.image" (dict "imageRoot" .Values.backup.image "global" .Values.global) -}}
{{- end -}}

{{/*
Return the proper volume permissions image name
*/}}
{{- define "citus.volumePermissions.image" -}}
{{- include "common.images.image" (dict "imageRoot" .Values.volumePermissions.image "global" .Values.global) -}}
{{- end -}}

{{/*
Return the proper image pull secrets
*/}}
{{- define "citus.imagePullSecrets" -}}
{{- include "common.images.renderPullSecrets" (dict "images" (list .Values.image .Values.metrics.image .Values.backup.image .Values.volumePermissions.image) "context" $) -}}
{{- end -}}

{{/*
Return the name of the service account of a component
Usage: {{ include "citus.serviceAccountName" (dict "component" "coordinator" "context" $) }}
*/}}
{{- define "citus.serviceAccountName" -}}
{{- $serviceAccount := (index .context.Values .component).serviceAccount -}}
{{- if $serviceAccount.create -}}
{{- default (printf "%s-%s" (include "common.names.fullname" .context) .component) $serviceAccount.name -}}
{{- else -}}
{{- default "default" $serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{/*
Return the name of the secret with the PostgreSQL credentials
*/}}
{{- define "citus.secretName" -}}
{{- if .Values.auth.existingSecret -}}
{{- tpl .Values.auth.existingSecret $ -}}
{{- else -}}
{{- include "common.names.fullname" . -}}
{{- end -}}
{{- end -}}

{{/*
Return the key of the "postgres" password in the secret
*/}}
{{- define "citus.adminPasswordKey" -}}
{{- if .Values.auth.existingSecret -}}
{{- tpl .Values.auth.secretKeys.adminPasswordKey $ -}}
{{- else -}}
postgres-password
{{- end -}}
{{- end -}}

{{/*
Return the key of the custom user password in the secret
*/}}
{{- define "citus.userPasswordKey" -}}
{{- if .Values.auth.existingSecret -}}
{{- tpl .Values.auth.secretKeys.userPasswordKey $ -}}
{{- else -}}
password
{{- end -}}
{{- end -}}

{{/*
Return true if there is a custom user to create
*/}}
{{- define "citus.customUser" -}}
{{- if and .Values.auth.username (ne .Values.auth.username "postgres") -}}
{{- true -}}
{{- end -}}
{{- end -}}

{{/*
Return a password (base64 encoded) for the generated secret. In order: the provided value, the value
already stored in the cluster, the value stored by chart versions before 2.0.0 (which named the
secret "<fullname>-secret"), and finally a random one.
Usage: {{ include "citus.password" (dict "value" .Values.auth.password "key" "password" "context" $) }}
*/}}
{{- define "citus.password" -}}
{{- $name := include "common.names.fullname" .context -}}
{{- $password := "" -}}
{{- if .value -}}
{{- $password = .value | toString | b64enc -}}
{{- end -}}
{{- if not $password -}}
{{- $password = include "common.secrets.lookup" (dict "secret" $name "key" .key "context" .context) -}}
{{- end -}}
{{- if not $password -}}
{{- $password = include "common.secrets.lookup" (dict "secret" (printf "%s-secret" $name) "key" .key "context" .context) -}}
{{- end -}}
{{- default (randAlphaNum 16 | b64enc) $password -}}
{{- end -}}

{{/*
Environment variables with the PostgreSQL credentials
*/}}
{{- define "citus.credentialsEnv" -}}
- name: POSTGRES_USER
  value: "postgres"
- name: POSTGRES_DB
  value: {{ .Values.auth.database | quote }}
{{- if .Values.auth.usePasswordFiles }}
- name: POSTGRES_PASSWORD_FILE
  value: {{ printf "/opt/citus/secrets/%s" (include "citus.adminPasswordKey" .) | quote }}
{{- else }}
- name: POSTGRES_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ include "citus.secretName" . }}
      key: {{ include "citus.adminPasswordKey" . }}
{{- end }}
{{- if (include "citus.customUser" .) }}
- name: CITUS_CUSTOM_USER
  value: {{ .Values.auth.username | quote }}
{{- if .Values.auth.usePasswordFiles }}
- name: CITUS_CUSTOM_PASSWORD_FILE
  value: {{ printf "/opt/citus/secrets/%s" (include "citus.userPasswordKey" .) | quote }}
{{- else }}
- name: CITUS_CUSTOM_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ include "citus.secretName" . }}
      key: {{ include "citus.userPasswordKey" . }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
Volume with the PostgreSQL credentials
*/}}
{{- define "citus.credentialsVolume" -}}
- name: citus-credentials
  secret:
    secretName: {{ include "citus.secretName" . }}
    items:
      - key: {{ include "citus.adminPasswordKey" . }}
        path: {{ include "citus.adminPasswordKey" . }}
      {{- if (include "citus.customUser" .) }}
      - key: {{ include "citus.userPasswordKey" . }}
        path: {{ include "citus.userPasswordKey" . }}
      {{- end }}
{{- end -}}

{{/*
Container lifecycle: the user's lifecycleHooks, plus the postStart hook that updates the citus
extension (postgresql.autoUpdateCitusExtension) and the preStop hook that stops PostgreSQL (stop.sh),
unless the user defined their own ones.
Usage: {{ include "citus.lifecycle" (dict "hooks" .Values.coordinator.lifecycleHooks "context" $) }}
*/}}
{{- define "citus.lifecycle" -}}
{{- $lifecycle := dict -}}
{{- if .hooks -}}
{{- $lifecycle = include "common.tplvalues.render" (dict "value" .hooks "context" .context) | fromYaml -}}
{{- end -}}
{{- if and .context.Values.postgresql.autoUpdateCitusExtension (not (hasKey $lifecycle "postStart")) -}}
{{- $_ := set $lifecycle "postStart" (dict "exec" (dict "command" (list "/bin/bash" "/opt/citus/scripts/citus-extension-update.sh"))) -}}
{{- end -}}
{{- if not (hasKey $lifecycle "preStop") -}}
{{- $_ := set $lifecycle "preStop" (dict "exec" (dict "command" (list "/bin/bash" "/opt/citus/scripts/stop.sh"))) -}}
{{- end -}}
{{- toYaml $lifecycle -}}
{{- end -}}

{{/*
Compile all warnings into a single message, and fail if there is any.
*/}}
{{- define "citus.validateValues" -}}
{{- $messages := list -}}
{{- $messages = append $messages (include "citus.validateValues.coordinator" .) -}}
{{- $messages = append $messages (include "citus.validateValues.worker" .) -}}
{{- $messages = append $messages (include "citus.validateValues.preload" .) -}}
{{- $messages = without $messages "" -}}
{{- $message := join "\n" $messages -}}
{{- if $message -}}
{{- printf "\nVALUES VALIDATION:\n%s" $message | fail -}}
{{- end -}}
{{- end -}}

{{/* Validate values of Citus - the coordinator is a single node */}}
{{- define "citus.validateValues.coordinator" -}}
{{- if gt (int .Values.coordinator.replicaCount) 1 -}}
citus: coordinator.replicaCount
    The chart does not configure replication between coordinators: a second replica would be
    an independent, empty database behind the same service. Set coordinator.replicaCount to 1.
{{- end -}}
{{- end -}}

{{/* Validate values of Citus - at least one worker */}}
{{- define "citus.validateValues.worker" -}}
{{- if lt (int .Values.worker.replicaCount) 1 -}}
citus: worker.replicaCount
    At least one worker is required. Current value: {{ .Values.worker.replicaCount }}
{{- end -}}
{{- end -}}

{{/* Validate values of Citus - citus must be the first preloaded library */}}
{{- define "citus.validateValues.preload" -}}
{{- if ne (trim (first (splitList "," .Values.postgresql.sharedPreloadLibraries))) "citus" -}}
citus: postgresql.sharedPreloadLibraries
    "citus" must be the first library of the list, PostgreSQL does not start otherwise.
{{- end -}}
{{- end -}}
