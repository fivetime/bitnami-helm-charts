{{/*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/* vim: set filetype=mustache: */}}

{{/*
Return the name of the StatefulSet. The driver runs as the controller when the name of its pod contains
"csi-controller", and a label with the name of the revision has to fit in 63 characters
*/}}
{{- define "juicefs-csi-driver.controller.fullname" -}}
{{- printf "%s-csi-controller" (include "common.names.fullname" . | trunc 37 | trimSuffix "-") -}}
{{- end -}}

{{/*
Return the name of the DaemonSet. The driver runs as the node plugin when the name of its pod contains
"csi-node", and Kubernetes cuts the names of the pods after 57 characters
*/}}
{{- define "juicefs-csi-driver.node.fullname" -}}
{{- printf "%s-csi-node" (include "common.names.fullname" . | trunc 48 | trimSuffix "-") -}}
{{- end -}}

{{/*
Return the name of the other objects of a component
Usage:
{{ include "juicefs-csi-driver.component.fullname" (dict "component" "controller" "context" $) }}
*/}}
{{- define "juicefs-csi-driver.component.fullname" -}}
{{- printf "%s-%s" (include "common.names.fullname" .context | trunc (int (sub 62 (len .component))) | trimSuffix "-") .component -}}
{{- end -}}

{{/*
Return the name of the ConfigMap with the configuration of the driver
*/}}
{{- define "juicefs-csi-driver.configMapName" -}}
{{- include "juicefs-csi-driver.component.fullname" (dict "component" "config" "context" .) -}}
{{- end -}}

{{/*
Return the name of the service account of the controller
*/}}
{{- define "juicefs-csi-driver.controller.serviceAccountName" -}}
{{- if .Values.controller.serviceAccount.create -}}
    {{- default (include "juicefs-csi-driver.component.fullname" (dict "component" "controller" "context" .)) .Values.controller.serviceAccount.name -}}
{{- else -}}
    {{- default "default" .Values.controller.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{/*
Return the name of the service account of the node plugin
*/}}
{{- define "juicefs-csi-driver.node.serviceAccountName" -}}
{{- if .Values.node.serviceAccount.create -}}
    {{- default (include "juicefs-csi-driver.component.fullname" (dict "component" "node" "context" .)) .Values.node.serviceAccount.name -}}
{{- else -}}
    {{- default "default" .Values.node.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{/*
Return the name of the PriorityClass of the mount pods
*/}}
{{- define "juicefs-csi-driver.mountPod.priorityClassName" -}}
{{- if .Values.mountPod.priorityClass.create -}}
    {{- default (printf "%s-mount" (include "common.names.fullname.namespace" .)) .Values.mountPod.priorityClass.name -}}
{{- else -}}
    {{- .Values.mountPod.priorityClass.name -}}
{{- end -}}
{{- end -}}

{{/*
Return the proper CSI driver image name
*/}}
{{- define "juicefs-csi-driver.image" -}}
{{ include "common.images.image" (dict "imageRoot" .Values.image "global" .Values.global) }}
{{- end -}}

{{/*
Return the proper mount pod image names
*/}}
{{- define "juicefs-csi-driver.mountPod.image" -}}
{{ include "common.images.image" (dict "imageRoot" .Values.mountPod.image "global" .Values.global) }}
{{- end -}}
{{- define "juicefs-csi-driver.mountPod.enterpriseImage" -}}
{{ include "common.images.image" (dict "imageRoot" .Values.mountPod.enterpriseImage "global" .Values.global) }}
{{- end -}}

{{/*
Return the proper Docker Image Registry Secret Names
*/}}
{{- define "juicefs-csi-driver.controller.imagePullSecrets" -}}
{{- include "common.images.renderPullSecrets" (dict "images" (list .Values.image .Values.csiProvisioner.image .Values.csiResizer.image .Values.csiSnapshotter.image .Values.csiLivenessProbe.image) "context" $) -}}
{{- end -}}

{{/*
Return the proper Docker Image Registry Secret Names of the node plugin. The mount pods get the same ones
*/}}
{{- define "juicefs-csi-driver.node.imagePullSecrets" -}}
{{- include "common.images.renderPullSecrets" (dict "images" (list .Values.image .Values.mountPod.image .Values.mountPod.enterpriseImage .Values.nodeDriverRegistrar.image .Values.csiLivenessProbe.image) "context" $) -}}
{{- end -}}

{{/*
Directory of the socket of the driver on the nodes
*/}}
{{- define "juicefs-csi-driver.node.pluginDir" -}}
{{- printf "%s/csi-plugins/%s" (trimSuffix "/" .Values.kubeletDir) .Values.driverName -}}
{{- end -}}

{{/*
Leader election arguments, the same ones for the driver and for the sidecars
*/}}
{{- define "juicefs-csi-driver.controller.leaderElectionArgs" -}}
{{- with .Values.controller.leaderElection -}}
{{- if .enabled -}}
- --leader-election
{{- if .namespace }}
- {{ printf "--leader-election-namespace=%s" (tpl .namespace $) | quote }}
{{- end }}
{{- if .leaseDuration }}
- {{ printf "--leader-election-lease-duration=%v" .leaseDuration | quote }}
{{- end }}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Arguments of the driver, for both components
*/}}
{{- define "juicefs-csi-driver.commonArgs" -}}
- --endpoint=$(CSI_ENDPOINT)
- --logtostderr
- --nodeid=$(NODE_NAME)
{{- if eq .Values.mountMode "process" }}
- --by-process=true
{{- end }}
{{- if .Values.globalConfig.enabled }}
- --config=/etc/config/config.yaml
{{- end }}
{{- end -}}

{{/*
Environment variables of the driver, for both components
*/}}
{{- define "juicefs-csi-driver.commonEnvVars" -}}
- name: DRIVER_NAME
  value: {{ .Values.driverName | quote }}
- name: POD_NAME
  valueFrom:
    fieldRef:
      fieldPath: metadata.name
- name: NODE_NAME
  valueFrom:
    fieldRef:
      fieldPath: spec.nodeName
{{- if eq .Values.mountMode "mountpod" }}
- name: JUICEFS_MOUNT_NAMESPACE
  valueFrom:
    fieldRef:
      fieldPath: metadata.namespace
- name: JUICEFS_MOUNT_PATH
  value: {{ .Values.jfsMountDir | quote }}
- name: JUICEFS_CONFIG_PATH
  value: {{ .Values.jfsConfigDir | quote }}
- name: JUICEFS_CE_MOUNT_IMAGE
  value: {{ include "juicefs-csi-driver.mountPod.image" . | quote }}
- name: JUICEFS_EE_MOUNT_IMAGE
  value: {{ include "juicefs-csi-driver.mountPod.enterpriseImage" . | quote }}
{{- if .Values.mountPod.shareByStorageClass }}
- name: STORAGE_CLASS_SHARE_MOUNT
  value: "true"
{{- end }}
{{- if .Values.mountPod.shareByFilesystem }}
- name: FS_SHARE_MOUNT
  value: "true"
{{- end }}
{{- if .Values.immutable }}
- name: JUICEFS_IMMUTABLE
  value: "true"
{{- end }}
{{- end }}
{{- end -}}

{{/*
Settings that all the CSI sidecars share
Usage:
{{ include "juicefs-csi-driver.sidecar" (dict "values" .Values.csiResizer "context" $) }}
*/}}
{{- define "juicefs-csi-driver.sidecar" -}}
image: {{ include "common.images.image" (dict "imageRoot" .values.image "global" .context.Values.global) }}
imagePullPolicy: {{ .values.image.pullPolicy | quote }}
{{- if .values.containerSecurityContext.enabled }}
securityContext: {{- include "common.compatibility.renderSecurityContext" (dict "secContext" .values.containerSecurityContext "context" .context) | nindent 2 }}
{{- end }}
{{- if .values.resources }}
resources: {{- toYaml .values.resources | nindent 2 }}
{{- else if ne .values.resourcesPreset "none" }}
resources: {{- include "common.resources.preset" (dict "type" .values.resourcesPreset) | nindent 2 }}
{{- end }}
volumeMounts:
  - name: plugin-dir
    mountPath: /csi
{{- end -}}

{{/*
Additional arguments of a CSI sidecar
*/}}
{{- define "juicefs-csi-driver.sidecar.args" -}}
- {{ printf "--v=%d" (int .values.logLevel) | quote }}
{{- if .values.extraArgs }}
{{ include "common.tplvalues.render" (dict "value" .values.extraArgs "context" .context) }}
{{- end }}
{{- end -}}

{{/*
Probes of the driver
Usage:
{{ include "juicefs-csi-driver.probes" (dict "values" .Values.controller "context" $) }}
*/}}
{{- define "juicefs-csi-driver.probes" -}}
{{- $probes := dict -}}
{{- range $kind := list "livenessProbe" "readinessProbe" "startupProbe" -}}
{{- $custom := get $.values (printf "custom%s" (title $kind)) -}}
{{- $default := get $.values $kind -}}
{{- if $custom -}}
{{- $_ := set $probes $kind $custom -}}
{{- else if $default.enabled -}}
{{- $_ := set $probes $kind (merge (dict "httpGet" (dict "path" "/healthz" "port" "health")) (omit $default "enabled")) -}}
{{- end -}}
{{- end -}}
{{- if $probes -}}
{{- include "common.tplvalues.render" (dict "value" $probes "context" .context) -}}
{{- end -}}
{{- end -}}

{{/*
Annotations of an object, together with the common ones
Usage:
{{ include "juicefs-csi-driver.annotations" (dict "annotations" .Values.foo.annotations "context" $) }}
*/}}
{{- define "juicefs-csi-driver.annotations" -}}
{{- $annotations := include "common.tplvalues.merge" (dict "values" (list (default dict .annotations) .context.Values.commonAnnotations) "context" .context) | fromYaml -}}
{{- if $annotations -}}
annotations: {{- toYaml $annotations | nindent 2 }}
{{- end -}}
{{- end -}}

{{/*
Compile all warnings into a single message, and call fail.
*/}}
{{- define "juicefs-csi-driver.validateValues" -}}
{{- $messages := list -}}
{{- $messages := append $messages (include "juicefs-csi-driver.validateValues.mountMode" .) -}}
{{- $messages := append $messages (include "juicefs-csi-driver.validateValues.leaderElection" .) -}}
{{- $messages := append $messages (include "juicefs-csi-driver.validateValues.snapshot" .) -}}
{{- $messages := append $messages (include "juicefs-csi-driver.validateValues.storageClasses" .) -}}
{{- $messages := without $messages "" -}}
{{- $message := join "\n" $messages -}}
{{- if $message -}}
{{-   printf "\nVALUES VALIDATION:\n%s" $message | fail -}}
{{- end -}}
{{- end -}}

{{/* Validate the mount mode */}}
{{- define "juicefs-csi-driver.validateValues.mountMode" -}}
{{- if not (has .Values.mountMode (list "mountpod" "process")) -}}
juicefs-csi-driver: mountMode
    The allowed values are "mountpod" and "process". The modes "sidecar" and
    "serverless" need an admission webhook, which this chart does not include.
{{- end -}}
{{- end -}}

{{/* Validate the leader election */}}
{{- define "juicefs-csi-driver.validateValues.leaderElection" -}}
{{- if and .Values.controller.enabled (gt (int .Values.controller.replicaCount) 1) (not .Values.controller.leaderElection.enabled) -}}
juicefs-csi-driver: controller.leaderElection.enabled
    Without leader election every replica would handle the same volumes. Set
    controller.leaderElection.enabled=true or controller.replicaCount=1.
{{- end -}}
{{- end -}}

{{/* Validate the snapshots */}}
{{- define "juicefs-csi-driver.validateValues.snapshot" -}}
{{- if and .Values.snapshot.enabled (eq .Values.mountMode "process") -}}
juicefs-csi-driver: snapshot.enabled
    The driver crashes when it takes a snapshot with mountMode=process. Set
    snapshot.enabled=false or mountMode=mountpod.
{{- end -}}
{{- end -}}

{{/* Validate the StorageClasses */}}
{{- define "juicefs-csi-driver.validateValues.storageClasses" -}}
{{- range $i, $sc := .Values.storageClasses -}}
{{- if ne (toString $sc.enabled) "false" -}}
{{- if or (not $sc.name) (and (not $sc.existingSecret) (not (($sc.backend).name))) }}
juicefs-csi-driver: storageClasses[{{ $i }}]
    A StorageClass needs a name, and either backend.name or existingSecret.
{{ end -}}
{{- if and $sc.pathPattern (or (not $.Values.controller.provisioner) (eq $.Values.mountMode "process")) }}
juicefs-csi-driver: storageClasses[{{ $i }}].pathPattern
    Only the provisioner of the driver supports it. Set
    controller.provisioner=true and mountMode=mountpod.
{{ end -}}
{{- end -}}
{{- end -}}
{{- end -}}
