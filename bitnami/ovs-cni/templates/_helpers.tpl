{{/*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/*
Return the proper OVS CNI image name
*/}}
{{- define "ovs-cni.image" -}}
{{- include "common.images.image" (dict "imageRoot" .Values.image "global" .Values.global) -}}
{{- end -}}

{{/*
Return the proper Docker Image Registry Secret Names
*/}}
{{- define "ovs-cni.imagePullSecrets" -}}
{{- include "common.images.renderPullSecrets" (dict "images" (list .Values.image) "context" $) -}}
{{- end -}}

{{/*
Create the name of the service account to use
*/}}
{{- define "ovs-cni.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
    {{- default (include "common.names.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
    {{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{/*
Return the names of the plugins to install, separated by spaces
*/}}
{{- define "ovs-cni.plugins" -}}
{{- $plugins := list -}}
{{- if .Values.plugins.ovs -}}{{- $plugins = append $plugins "ovs" -}}{{- end -}}
{{- if .Values.plugins.mirrorProducer -}}{{- $plugins = append $plugins "ovs-mirror-producer" -}}{{- end -}}
{{- if .Values.plugins.mirrorConsumer -}}{{- $plugins = append $plugins "ovs-mirror-consumer" -}}{{- end -}}
{{- join " " $plugins -}}
{{- end -}}

{{/*
Return the address of the OVS database as the plugins on the host see it
*/}}
{{- define "ovs-cni.socketFile" -}}
{{- if eq .Values.ovsSocket.type "tcp" -}}
{{- printf "tcp:%s:%d" .Values.ovsSocket.host (int .Values.ovsSocket.port) -}}
{{- else -}}
{{- printf "unix:%s" .Values.ovsSocket.path -}}
{{- end -}}
{{- end -}}

{{/*
Return the address of the OVS database as the marker sees it
*/}}
{{- define "ovs-cni.markerSocket" -}}
{{- if eq .Values.ovsSocket.type "tcp" -}}
{{- include "ovs-cni.socketFile" . -}}
{{- else -}}
{{- printf "unix:%s%s" .Values.CNIMountPath .Values.ovsSocket.path -}}
{{- end -}}
{{- end -}}

{{/*
Return the command of the probes. The marker updates the file every marker.healthCheckInterval seconds,
so it may be at most twice as old, but at least 2 minutes
*/}}
{{- define "ovs-cni.probeCommand" -}}
{{- $maxAge := max 2 (div (add (mul 2 (int .Values.marker.healthCheckInterval)) 59) 60) -}}
command:
  - /bin/sh
  - -c
  - find /tmp/healthy -mmin -{{ $maxAge }} | grep -q .
{{- end -}}

{{/*
Compile all warnings into a single message, and call fail.
*/}}
{{- define "ovs-cni.validateValues" -}}
{{- $messages := list -}}
{{- $messages = append $messages (include "ovs-cni.validateValues.hostCNIBinDir" .) -}}
{{- $messages = append $messages (include "ovs-cni.validateValues.plugins" .) -}}
{{- $messages = append $messages (include "ovs-cni.validateValues.marker" .) -}}
{{- $messages = append $messages (include "ovs-cni.validateValues.ovsSocket" .) -}}
{{- $messages = without $messages "" -}}
{{- if $messages -}}
{{- printf "\nVALUES VALIDATION:\n%s" (join "\n" $messages) | fail -}}
{{- end -}}
{{- end -}}

{{/* Validate values of OVS CNI - Directory of the plugins */}}
{{- define "ovs-cni.validateValues.hostCNIBinDir" -}}
{{- if not (regexMatch "^/[^/]" (toString .Values.hostCNIBinDir)) }}
ovs-cni: hostCNIBinDir
    An absolute path is required.
{{- end -}}
{{- end -}}

{{/* Validate values of OVS CNI - Plugins */}}
{{- define "ovs-cni.validateValues.plugins" -}}
{{- if not (include "ovs-cni.plugins" .) }}
ovs-cni: plugins.ovs, plugins.mirrorProducer, plugins.mirrorConsumer
    At least one of them must be true.
{{- end -}}
{{- end -}}

{{/* Validate values of OVS CNI - Marker */}}
{{- define "ovs-cni.validateValues.marker" -}}
{{- if .Values.marker.enabled -}}
{{- range $name := list "updateInterval" "reconcileInterval" "healthCheckInterval" -}}
{{- if lt (int (index $.Values.marker $name)) 1 }}
ovs-cni: marker.{{ $name }}
    Must be at least 1.
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of OVS CNI - OVS database */}}
{{- define "ovs-cni.validateValues.ovsSocket" -}}
{{- if eq .Values.ovsSocket.type "unix" -}}
{{- if not (regexMatch "^/[^/:]+/[^:]+$" (toString .Values.ovsSocket.path)) }}
ovs-cni: ovsSocket.path
    An absolute path of a file in a directory is required. It must not contain a colon.
{{- end -}}
{{- else if eq .Values.ovsSocket.type "tcp" -}}
{{- if or (not .Values.ovsSocket.host) (contains ":" (toString .Values.ovsSocket.host)) }}
ovs-cni: ovsSocket.host
    A host name or an IPv4 address is required if ovsSocket.type is "tcp". The marker does not support IPv6 addresses.
{{- end -}}
{{- if and (or (hasPrefix "127." .Values.ovsSocket.host) (eq .Values.ovsSocket.host "localhost")) (not .Values.hostNetwork) }}
ovs-cni: hostNetwork
    Must be true if ovsSocket.host is an address of the node itself.
{{- end -}}
{{- else }}
ovs-cni: ovsSocket.type
    Allowed values: "unix" and "tcp".
{{- end -}}
{{- end -}}
