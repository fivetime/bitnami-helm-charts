{{/*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/*
Return the proper Userspace CNI image name
*/}}
{{- define "userspace-cni.image" -}}
{{- include "common.images.image" (dict "imageRoot" .Values.image "global" .Values.global) -}}
{{- end -}}

{{/*
Return the proper Docker Image Registry Secret Names
*/}}
{{- define "userspace-cni.imagePullSecrets" -}}
{{- include "common.images.renderPullSecrets" (dict "images" (list .Values.image) "context" $) -}}
{{- end -}}

{{/*
Create the name of the service account to use
*/}}
{{- define "userspace-cni.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
    {{- default (include "common.names.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
    {{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{/*
Return the directory of the kubeconfig on the host
*/}}
{{- define "userspace-cni.kubeconfigDir" -}}
{{- printf "%s/%s" (trimSuffix "/" .Values.hostCNINetDir) .Values.kubeconfig.subDir -}}
{{- end -}}

{{/*
Return the path of the kubeconfig on the host
*/}}
{{- define "userspace-cni.kubeconfigPath" -}}
{{- printf "%s/%s" (include "userspace-cni.kubeconfigDir" .) .Values.kubeconfig.fileName -}}
{{- end -}}

{{/*
Return the path of the API socket of VPP
*/}}
{{- define "userspace-cni.vppAPISocket" -}}
{{- default (printf "%s/api.sock" (trimSuffix "/" .Values.restoreDaemon.hostVPPRunDir)) .Values.restoreDaemon.vppAPISocket -}}
{{- end -}}

{{/*
Return true if something uses the Kubernetes API
*/}}
{{- define "userspace-cni.needsAPIAccess" -}}
{{- if or .Values.kubeconfig.enabled .Values.restoreDaemon.enabled -}}
    {{- true -}}
{{- end -}}
{{- end -}}

{{/*
Compile all warnings into a single message, and call fail.
*/}}
{{- define "userspace-cni.validateValues" -}}
{{- $messages := list -}}
{{- $messages = append $messages (include "userspace-cni.validateValues.paths" .) -}}
{{- $messages = append $messages (include "userspace-cni.validateValues.kubeconfig" .) -}}
{{- $messages = append $messages (include "userspace-cni.validateValues.metrics" .) -}}
{{- $messages = without $messages "" -}}
{{- if $messages -}}
{{- printf "\nVALUES VALIDATION:\n%s" (join "\n" $messages) | fail -}}
{{- end -}}
{{- end -}}

{{/* Validate values of Userspace CNI - Paths on the host */}}
{{- define "userspace-cni.validateValues.paths" -}}
{{- range $name, $path := dict "hostCNIBinDir" .Values.hostCNIBinDir "hostCNINetDir" .Values.hostCNINetDir "restoreDaemon.hostVPPRunDir" .Values.restoreDaemon.hostVPPRunDir -}}
{{- if not (regexMatch "^/[^/]" (toString $path)) }}
userspace-cni: {{ $name }}
    An absolute path is required.
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of Userspace CNI - Kubeconfig */}}
{{- define "userspace-cni.validateValues.kubeconfig" -}}
{{- if .Values.kubeconfig.enabled -}}
{{- if or (not .Values.kubeconfig.subDir) (not .Values.kubeconfig.fileName) }}
userspace-cni: kubeconfig.subDir, kubeconfig.fileName
    Both are required.
{{- end -}}
{{- if lt (int .Values.kubeconfig.refreshInterval) 1 }}
userspace-cni: kubeconfig.refreshInterval
    Must be at least 1.
{{- end -}}
{{- if and .Values.terminationGracePeriodSeconds (le (int .Values.terminationGracePeriodSeconds) (int .Values.kubeconfig.refreshInterval)) }}
userspace-cni: terminationGracePeriodSeconds
    Must be longer than kubeconfig.refreshInterval.
{{- end -}}
{{- end -}}
{{- if and (include "userspace-cni.needsAPIAccess" .) (lt (int .Values.kubeconfig.tokenExpirationSeconds) 600) }}
userspace-cni: kubeconfig.tokenExpirationSeconds
    Must be at least 600.
{{- end -}}
{{- end -}}

{{/* Validate values of Userspace CNI - Metrics */}}
{{- define "userspace-cni.validateValues.metrics" -}}
{{- $metrics := .Values.restoreDaemon.metrics -}}
{{- if and $metrics.enabled (not .Values.restoreDaemon.enabled) }}
userspace-cni: restoreDaemon.metrics.enabled
    Only the restore daemon has metrics. Set restoreDaemon.enabled too.
{{- end -}}
{{- if and (or $metrics.serviceMonitor.enabled $metrics.prometheusRule.enabled) (not $metrics.enabled) }}
userspace-cni: restoreDaemon.metrics.enabled
    Required for restoreDaemon.metrics.serviceMonitor and restoreDaemon.metrics.prometheusRule.
{{- end -}}
{{- end -}}
