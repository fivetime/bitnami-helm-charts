{{/*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/*
Return the proper Multus CNI image name.
When `mode=thick` is selected and the configured `image.tag` does not already
contain the substring "thick", append a `-thick` suffix so the user does not
have to remember to switch tag families when flipping the mode.
*/}}
{{- define "multus-cni.image" -}}
{{- $imageRoot := deepCopy .Values.image -}}
{{- $tag := default "stable" $imageRoot.tag -}}
{{- if and (eq .Values.mode "thick") (not (contains "thick" $tag)) (not $imageRoot.digest) -}}
{{- $_ := set $imageRoot "tag" (printf "%s-thick" $tag) -}}
{{- end -}}
{{- include "common.images.image" (dict "imageRoot" $imageRoot "global" .Values.global) -}}
{{- end -}}

{{/*
Return the proper Docker Image Registry Secret Names
*/}}
{{- define "multus-cni.imagePullSecrets" -}}
{{- include "common.images.pullSecrets" (dict "images" (list .Values.image) "global" .Values.global) -}}
{{- end -}}

{{/*
 Create the name of the service account to use
 */}}
{{- define "multus-cni.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
    {{- default (include "common.names.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
    {{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{/*
Return the CNI binary directory
*/}}
{{- define "multus-cni.cniBinDir" -}}
{{- default "/opt/cni/bin" .Values.hostCNIBinDir -}}
{{- end -}}

{{/*
Return the configuration of the daemon (thick mode)
*/}}
{{- define "multus-cni.daemonConfig" -}}
{{- $config := deepCopy .Values.thick.daemonConfig -}}
{{- $hostRunDir := trimSuffix "/" .Values.thick.hostRunDir -}}
{{- $hostRunMountPath := trimSuffix "/" .Values.thick.hostRunMountPath -}}
{{- $socketDir := trimSuffix "/" $config.socketDir -}}
{{- $socketPrefix := printf "%s/" $hostRunMountPath -}}
{{- if not (hasPrefix $socketPrefix $socketDir) -}}
{{- fail "thick.daemonConfig.socketDir must be a child of thick.hostRunMountPath; multus-daemon removes and recreates the socket directory during startup" -}}
{{- end -}}
{{- $socketRelativePath := trimPrefix $socketPrefix $socketDir -}}
{{- $_ := set $config "daemonSocketDir" (printf "%s/%s/" $hostRunDir $socketRelativePath) -}}
{{- $cniBinDir := include "multus-cni.cniBinDir" . -}}
{{- if and (ne $cniBinDir "/opt/cni/bin") (not $config.binDir) -}}
{{- $_ := set $config "binDir" $cniBinDir -}}
{{- end -}}
{{- if .Values.image.debug -}}
{{- $_ := set $config "logLevel" "debug" -}}
{{- end -}}
{{- if .Values.metrics.enabled -}}
{{- $_ := set $config "metricsPort" (int .Values.metrics.port) -}}
{{- end -}}
{{- $config | toPrettyJson -}}
{{- end -}}

{{/*
Compile all warnings into a single message.
*/}}
{{- define "multus-cni.validateValues" -}}
{{- $messages := list -}}
{{- $messages := append $messages (include "multus-cni.validateValues.mode" .) -}}
{{- $messages := without $messages "" -}}
{{- $message := join "\n" $messages -}}

{{- if $message -}}
{{-   printf "\nVALUES VALIDATION:\n%s" $message | fail -}}
{{- end -}}
{{- end -}}

{{/*
Validate values of Multus CNI - mode must be "thin" or "thick"
*/}}
{{- define "multus-cni.validateValues.mode" -}}
{{- if not (has .Values.mode (list "thin" "thick")) -}}
multus-cni: mode
    Invalid mode selected. Valid values are "thin" and "thick".
    Please set a valid mode (--set mode="xxxx")
{{- end -}}
{{- end -}}
