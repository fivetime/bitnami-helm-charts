{{/*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/* vim: set filetype=mustache: */}}
{{/*
Return the proper Apache Traffic Server image name
*/}}
{{- define "trafficserver.image" -}}
{{ include "common.images.image" (dict "imageRoot" .Values.image "global" .Values.global) }}
{{- end -}}

{{/*
Return the proper Docker Image Registry Secret Names
*/}}
{{- define "trafficserver.imagePullSecrets" -}}
{{ include "common.images.renderPullSecrets" (dict "images" (list .Values.image) "context" $) }}
{{- end -}}

{{/*
Return the custom records.yaml configmap name
*/}}
{{- define "trafficserver.recordsConfigmapName" -}}
{{- if .Values.existingRecordsConfigmap -}}
    {{- printf "%s" (tpl .Values.existingRecordsConfigmap $) -}}
{{- else -}}
    {{- printf "%s-records" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
Return the custom remap.config configmap name
*/}}
{{- define "trafficserver.remapConfigmapName" -}}
{{- if .Values.existingRemapConfigmap -}}
    {{- printf "%s" (tpl .Values.existingRemapConfigmap $) -}}
{{- else -}}
    {{- printf "%s-remap" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
Return the custom plugin.config configmap name
*/}}
{{- define "trafficserver.pluginConfigmapName" -}}
{{- if .Values.existingPluginConfigmap -}}
    {{- printf "%s" (tpl .Values.existingPluginConfigmap $) -}}
{{- else -}}
    {{- printf "%s-plugin" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
Return the custom storage.config configmap name
*/}}
{{- define "trafficserver.storageConfigmapName" -}}
{{- if .Values.existingStorageConfigmap -}}
    {{- printf "%s" (tpl .Values.existingStorageConfigmap $) -}}
{{- else -}}
    {{- printf "%s-storage" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
Return the startup script configmap name
*/}}
{{- define "trafficserver.startupScriptConfigmapName" -}}
{{- printf "%s-startup" (include "common.names.fullname" .) -}}
{{- end -}}

{{/*
Return the ip_allow.yaml configmap name
*/}}
{{- define "trafficserver.ipAllowConfigmapName" -}}
{{- if .Values.existingIpAllowConfigmap -}}
    {{- printf "%s" (tpl .Values.existingIpAllowConfigmap $) -}}
{{- else -}}
    {{- printf "%s-ip-allow" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
Return the sni.yaml configmap name
*/}}
{{- define "trafficserver.sniConfigmapName" -}}
{{- if .Values.existingSniConfigmap -}}
    {{- printf "%s" (tpl .Values.existingSniConfigmap $) -}}
{{- else -}}
    {{- printf "%s-sni" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
Return the logging.yaml configmap name
*/}}
{{- define "trafficserver.loggingConfigmapName" -}}
{{- if .Values.existingLoggingConfigmap -}}
    {{- printf "%s" (tpl .Values.existingLoggingConfigmap $) -}}
{{- else -}}
    {{- printf "%s-logging" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
Return the cache.config configmap name
*/}}
{{- define "trafficserver.cacheConfigmapName" -}}
{{- if .Values.existingCacheConfigmap -}}
    {{- printf "%s" (tpl .Values.existingCacheConfigmap $) -}}
{{- else -}}
    {{- printf "%s-cache" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
Return the parent.config configmap name
*/}}
{{- define "trafficserver.parentConfigmapName" -}}
{{- if .Values.existingParentConfigmap -}}
    {{- printf "%s" (tpl .Values.existingParentConfigmap $) -}}
{{- else -}}
    {{- printf "%s-parent" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
Return the strategies.yaml configmap name
*/}}
{{- define "trafficserver.strategiesConfigmapName" -}}
{{- if .Values.existingStrategiesConfigmap -}}
    {{- printf "%s" (tpl .Values.existingStrategiesConfigmap $) -}}
{{- else -}}
    {{- printf "%s-strategies" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
Return the ssl_multicert.config configmap name
*/}}
{{- define "trafficserver.sslMulticertConfigmapName" -}}
{{- if .Values.existingSslMulticertConfigmap -}}
    {{- printf "%s" (tpl .Values.existingSslMulticertConfigmap $) -}}
{{- else -}}
    {{- printf "%s-ssl-multicert" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
Return the hosting.config configmap name
*/}}
{{- define "trafficserver.hostingConfigmapName" -}}
{{- if .Values.existingHostingConfigmap -}}
    {{- printf "%s" (tpl .Values.existingHostingConfigmap $) -}}
{{- else -}}
    {{- printf "%s-hosting" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
Return the volume.config configmap name
*/}}
{{- define "trafficserver.volumeConfigmapName" -}}
{{- if .Values.existingVolumeConfigmap -}}
    {{- printf "%s" (tpl .Values.existingVolumeConfigmap $) -}}
{{- else -}}
    {{- printf "%s-volume" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
Return the splitdns.config configmap name
*/}}
{{- define "trafficserver.splitdnsConfigmapName" -}}
{{- if .Values.existingSplitdnsConfigmap -}}
    {{- printf "%s" (tpl .Values.existingSplitdnsConfigmap $) -}}
{{- else -}}
    {{- printf "%s-splitdns" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
Return the socks.config configmap name
*/}}
{{- define "trafficserver.socksConfigmapName" -}}
{{- if .Values.existingSocksConfigmap -}}
    {{- printf "%s" (tpl .Values.existingSocksConfigmap $) -}}
{{- else -}}
    {{- printf "%s-socks" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
Return the jsonrpc.yaml configmap name
*/}}
{{- define "trafficserver.jsonrpcConfigmapName" -}}
{{- if .Values.existingJsonrpcConfigmap -}}
    {{- printf "%s" (tpl .Values.existingJsonrpcConfigmap $) -}}
{{- else -}}
    {{- printf "%s-jsonrpc" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
Create the name of the service account to use
*/}}
{{- define "trafficserver.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
    {{ default (include "common.names.fullname" .) .Values.serviceAccount.name }}
{{- else -}}
    {{ default "default" .Values.serviceAccount.name }}
{{- end -}}
{{- end -}}

{{/*
Create the name of the headless service
*/}}
{{- define "trafficserver.headless.fullname" -}}
{{- printf "%s-headless" (include "common.names.fullname" .) -}}
{{- end -}}

{{/*
Compile all warnings into a single message, and call fail.
*/}}
{{- define "trafficserver.validateValues" -}}
{{- $messages := list -}}
{{- $messages := append $messages (include "trafficserver.validateValues.statefulset" .) -}}
{{- $messages := append $messages (include "trafficserver.validateValues.clusterMode" .) -}}
{{- $messages := append $messages (include "trafficserver.validateValues.persistence" .) -}}
{{- $messages := append $messages (include "trafficserver.validateValues.ports" .) -}}
{{- $messages := append $messages (include "trafficserver.validateValues.stop" .) -}}
{{- $messages := append $messages (include "trafficserver.validateValues.pdb" .) -}}
{{- $messages := append $messages (include "trafficserver.validateValues.extraVolumes" .) -}}
{{- $messages := without $messages "" -}}
{{- $message := join "\n" $messages -}}

{{- if $message -}}
{{-   printf "\nVALUES VALIDATION:\n%s" $message | fail -}}
{{- end -}}
{{- end -}}

{{/* Validate values of Apache Traffic Server - StatefulSet */}}
{{- define "trafficserver.validateValues.statefulset" -}}
{{- if not (has .Values.podManagementPolicy (list "Parallel" "OrderedReady")) }}
trafficserver: podManagementPolicy
    Allowed values are Parallel and OrderedReady.
{{- end -}}
{{- if not (has .Values.updateStrategy.type (list "RollingUpdate" "OnDelete")) }}
trafficserver: updateStrategy.type
    Allowed values are RollingUpdate and OnDelete.
{{- end -}}
{{- end -}}

{{/* Validate values of Apache Traffic Server - Cluster mode */}}
{{- define "trafficserver.validateValues.clusterMode" -}}
{{- if .Values.clusterMode.enabled -}}
{{- if lt (int .Values.replicaCount) 2 }}
trafficserver: clusterMode.enabled
    The cluster mode requires at least two replicas (replicaCount).
{{- end -}}
{{- if not (has .Values.clusterMode.hashKey (list "cache_key" "url" "path" "path+query" "path+fragment" "hostname")) }}
trafficserver: clusterMode.hashKey
    Allowed values are cache_key, url, path, path+query, path+fragment and hostname.
{{- end -}}
{{- if not (has .Values.clusterMode.hashUrl (list "request" "cache" "parent")) }}
trafficserver: clusterMode.hashUrl
    Allowed values are request, cache and parent.
{{- end -}}
{{- if .Values.strategiesConfig }}
trafficserver: strategiesConfig
    The cluster mode generates strategies.yaml. Set either clusterMode.enabled or strategiesConfig.
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of Apache Traffic Server - Volumes */}}
{{- define "trafficserver.validateValues.persistence" -}}
{{- range $name, $persistence := dict "persistence" .Values.persistence "logsPersistence" .Values.logsPersistence -}}
{{- if and $persistence.enabled $persistence.existingClaim (gt (int $.Values.replicaCount) 1) }}
trafficserver: {{ $name }}.existingClaim
    Only one replica can use an existing claim. Each replica needs a volume of its own.
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of Apache Traffic Server - Ports */}}
{{- define "trafficserver.validateValues.ports" -}}
{{- $serverPorts := dig "records" "http" "server_ports" "" .Values.recordsConfig | toString -}}
{{- if and $serverPorts (not .Values.existingRecordsConfigmap) -}}
{{- range $name, $port := .Values.containerPorts -}}
{{- if and $port (not (regexMatch (printf "(^|[ ,:=])%v($|[ ,:])" $port) $serverPorts)) }}
trafficserver: containerPorts.{{ $name }}
    recordsConfig.records.http.server_ports does not contain the port {{ $port }}. Remove server_ports to generate it.
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of Apache Traffic Server - Time to stop */}}
{{- define "trafficserver.validateValues.stop" -}}
{{- if and .Values.terminationGracePeriodSeconds (not .Values.lifecycleHooks) -}}
{{- $shutdown := dig "records" "stop" "shutdown_timeout" 0 .Values.recordsConfig -}}
{{- if le (int .Values.terminationGracePeriodSeconds) (add (int .Values.preStopSleepSeconds) (int $shutdown)) }}
trafficserver: terminationGracePeriodSeconds
    It must be longer than preStopSleepSeconds and recordsConfig.records.stop.shutdown_timeout together.
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of Apache Traffic Server - PodDisruptionBudget */}}
{{- define "trafficserver.validateValues.pdb" -}}
{{- if and .Values.pdb.create .Values.pdb.minAvailable .Values.pdb.maxUnavailable }}
trafficserver: pdb.minAvailable, pdb.maxUnavailable
    Set only one of them.
{{- end -}}
{{- end -}}

{{/* Validate values of Apache Traffic Server - Incorrect extra volume settings */}}
{{- define "trafficserver.validateValues.extraVolumes" -}}
{{- if and (.Values.extraVolumes) (not (or .Values.extraVolumeMounts .Values.sidecars)) -}}
trafficserver: missing-extra-volume-mounts
    You specified extra volumes but not mount points for them. Please set
    the extraVolumeMounts value or use them in sidecars
{{- end -}}
{{- end -}}
