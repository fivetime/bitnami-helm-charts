{{- /*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/*
Return the proper Nacos image name
*/}}
{{- define "nacos.image" -}}
{{- include "common.images.image" (dict "imageRoot" .Values.image "global" .Values.global) -}}
{{- end -}}

{{/*
Return the proper peer finder image name
*/}}
{{- define "nacos.peerFinder.image" -}}
{{- include "common.images.image" (dict "imageRoot" .Values.peerFinder.image "global" .Values.global) -}}
{{- end -}}

{{/*
Return the proper database client image name
*/}}
{{- define "nacos.initDatabase.image" -}}
{{- include "common.images.image" (dict "imageRoot" (get .Values.initDatabase .Values.externalDatabase.type).image "global" .Values.global) -}}
{{- end -}}

{{/*
Images the release uses, as a list under the key `images`
*/}}
{{- define "nacos.images" -}}
{{- $images := list .Values.image -}}
{{- if include "nacos.peerFinder.enabled" . -}}
{{- $images = append $images .Values.peerFinder.image -}}
{{- end -}}
{{- if include "nacos.initDatabase.enabled" . -}}
{{- $images = append $images (get .Values.initDatabase .Values.externalDatabase.type).image -}}
{{- end -}}
{{- dict "images" $images | toYaml -}}
{{- end -}}

{{/*
Return the proper Docker Image Registry Secret Names
*/}}
{{- define "nacos.imagePullSecrets" -}}
{{- include "common.images.renderPullSecrets" (dict "images" (include "nacos.images" . | fromYaml).images "context" $) -}}
{{- end -}}

{{/*
Create the name of the service account to use
*/}}
{{- define "nacos.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (include "common.names.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
{{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{/*
Name of the headless service
*/}}
{{- define "nacos.headlessServiceName" -}}
{{- printf "%s-headless" (include "common.names.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Name of the secret with the credentials of Nacos
*/}}
{{- define "nacos.secretName" -}}
{{- if .Values.auth.existingSecret -}}
{{- tpl .Values.auth.existingSecret . -}}
{{- else -}}
{{- include "common.names.fullname" . -}}
{{- end -}}
{{- end -}}

{{/*
Key of that secret with one of the credentials.
Usage: {{ include "nacos.secretKey" (dict "existing" .Values.auth.existingSecretTokenKey "key" "token" "context" $) }}
*/}}
{{- define "nacos.secretKey" -}}
{{- ternary .existing .key (not (empty .context.Values.auth.existingSecret)) -}}
{{- end -}}

{{/*
Name and key of the secret with the database password
*/}}
{{- define "nacos.database.secretName" -}}
{{- if .Values.externalDatabase.existingSecret -}}
{{- tpl .Values.externalDatabase.existingSecret . -}}
{{- else -}}
{{- printf "%s-externaldb" (include "common.names.fullname" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{- define "nacos.database.secretKey" -}}
{{- ternary .Values.externalDatabase.existingSecretPasswordKey "password" (not (empty .Values.externalDatabase.existingSecret)) -}}
{{- end -}}

{{/*
Port of the database
*/}}
{{- define "nacos.database.port" -}}
{{- if .Values.externalDatabase.port -}}
{{- int .Values.externalDatabase.port -}}
{{- else -}}
{{- ternary 5432 3306 (eq .Values.externalDatabase.type "postgresql") -}}
{{- end -}}
{{- end -}}

{{/*
JDBC URL of the database
*/}}
{{- define "nacos.database.jdbcUrl" -}}
{{- $db := .Values.externalDatabase -}}
{{- $defaults := dict
  "mysql" "characterEncoding=utf8&connectTimeout=10000&socketTimeout=30000&autoReconnect=true&useSSL=false&allowPublicKeyRetrieval=true"
  "postgresql" "tcpKeepAlive=true&reWriteBatchedInserts=true&ApplicationName=nacos" -}}
{{- printf "jdbc:%s://%s:%s/%s?%s" $db.type (tpl $db.host .) (include "nacos.database.port" .) $db.database (default (get $defaults $db.type) $db.jdbcParameters) -}}
{{- end -}}

{{/*
Return true if the containers that depend on the values are needed
*/}}
{{- define "nacos.peerFinder.enabled" -}}
{{- if and (eq .Values.architecture "cluster") .Values.peerFinder.enabled -}}
true
{{- end -}}
{{- end -}}

{{- define "nacos.initDatabase.enabled" -}}
{{- if and .Values.externalDatabase.enabled .Values.initDatabase.enabled -}}
true
{{- end -}}
{{- end -}}

{{/*
Return true if the AI registry listens
*/}}
{{- define "nacos.aiRegistry.enabled" -}}
{{- if or .Values.aiRegistry.mcp.enabled .Values.aiRegistry.skill.enabled -}}
true
{{- end -}}
{{- end -}}

{{/*
Number of nodes
*/}}
{{- define "nacos.replicaCount" -}}
{{- ternary 1 (int .Values.replicaCount) (eq .Values.architecture "standalone") -}}
{{- end -}}

{{/*
Name of the ConfigMap with the properties
*/}}
{{- define "nacos.configmapName" -}}
{{- if .Values.existingConfigmap -}}
{{- tpl .Values.existingConfigmap . -}}
{{- else -}}
{{- include "common.names.fullname" . -}}
{{- end -}}
{{- end -}}

{{/*
Ports the nodes use between them: gRPC and Raft. Nacos derives them from the main one.
*/}}
{{- define "nacos.clusterPorts" -}}
{{- $client := int .Values.containerPorts.client -}}
- port: {{ $client }}
- port: {{ add $client 1000 }}
- port: {{ add $client 1001 }}
- port: {{ sub $client 1000 }}
{{- end -}}

{{/*
Validate the values
*/}}
{{- define "nacos.validateValues" -}}
{{- $messages := list -}}
{{- $messages = append $messages (include "nacos.validateValues.architecture" .) -}}
{{- $messages = append $messages (include "nacos.validateValues.database" .) -}}
{{- $messages = append $messages (include "nacos.validateValues.token" .) -}}
{{- $messages = append $messages (include "nacos.validateValues.hpa" .) -}}
{{- $messages = without $messages "" -}}
{{- $message := join "\n" $messages -}}
{{- if $message -}}
{{- printf "\nVALUES VALIDATION:\n%s" $message | fail -}}
{{- end -}}
{{- end -}}

{{- define "nacos.validateValues.architecture" -}}
{{- if not (has .Values.architecture (list "standalone" "cluster")) -}}
nacos: architecture
    `{{ .Values.architecture }}` is not an architecture. Use `standalone` or `cluster`.
{{- else if and .Values.persistence.existingClaim (eq .Values.architecture "cluster") -}}
nacos: persistence.existingClaim
    The nodes of a cluster cannot share a volume. Only use it with architecture=standalone.
{{- end -}}
{{- end -}}

{{- define "nacos.validateValues.database" -}}
{{- if .Values.externalDatabase.enabled -}}
{{- if not (has .Values.externalDatabase.type (list "mysql" "postgresql")) -}}
nacos: externalDatabase.type
    `{{ .Values.externalDatabase.type }}` is not supported. Use `mysql` or `postgresql`.
{{- else if not .Values.externalDatabase.host -}}
nacos: externalDatabase.host
    Set the host of the database, or externalDatabase.enabled=false to use the embedded one.
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "nacos.validateValues.token" -}}
{{- if and .Values.auth.token (not .Values.auth.existingSecret) -}}
{{- if lt (len (b64dec .Values.auth.token)) 32 -}}
nacos: auth.token
    It has to be the Base64 encoding of at least 32 bytes, for example `openssl rand -base64 48`.
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "nacos.validateValues.hpa" -}}
{{- if .Values.autoscaling.hpa.enabled -}}
{{- if not (and (include "nacos.peerFinder.enabled" .) .Values.externalDatabase.enabled) -}}
nacos: autoscaling.hpa.enabled
    Autoscaling needs architecture=cluster, peerFinder.enabled=true and an external database.
{{- end -}}
{{- end -}}
{{- end -}}
