{{/*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/*
Pod template of the Deployment and the StatefulSet
*/}}
{{- define "envoy.podTemplate" -}}
{{- $podLabels := include "common.tplvalues.merge" ( dict "values" ( list .Values.podLabels .Values.commonLabels) "context" . ) -}}
metadata:
  labels: {{- include "common.labels.standard" ( dict "customLabels" $podLabels "context" $ ) | nindent 4 }}
    app.kubernetes.io/component: envoy
  {{- if or (not .Values.existingConfigMap) .Values.podAnnotations .Values.commonAnnotations }}
  annotations:
    {{- if not .Values.existingConfigMap }}
    checksum/config: {{ include (print $.Template.BasePath "/configmap.yaml") . | sha256sum }}
    {{- end }}
    {{- if or .Values.podAnnotations .Values.commonAnnotations }}
    {{- $annotations := include "common.tplvalues.merge" (dict "values" (list .Values.podAnnotations .Values.commonAnnotations) "context" .) }}
    {{- include "common.tplvalues.render" (dict "value" $annotations "context" .) | nindent 4 }}
    {{- end }}
  {{- end }}
spec:
  serviceAccountName: {{ include "envoy.serviceAccountName" . }}
  {{- include "envoy.imagePullSecrets" . | nindent 2 }}
  automountServiceAccountToken: {{ .Values.automountServiceAccountToken }}
  {{- if .Values.hostAliases }}
  hostAliases: {{- include "common.tplvalues.render" (dict "value" .Values.hostAliases "context" $) | nindent 4 }}
  {{- end }}
  {{- if .Values.affinity }}
  affinity: {{- include "common.tplvalues.render" ( dict "value" .Values.affinity "context" $) | nindent 4 }}
  {{- else }}
  affinity:
    podAffinity: {{- include "common.affinities.pods" (dict "type" .Values.podAffinityPreset "component" "envoy" "customLabels" $podLabels "context" $) | nindent 6 }}
    podAntiAffinity: {{- include "common.affinities.pods" (dict "type" .Values.podAntiAffinityPreset "component" "envoy" "customLabels" $podLabels "context" $) | nindent 6 }}
    nodeAffinity: {{- include "common.affinities.nodes" (dict "type" .Values.nodeAffinityPreset.type "key" .Values.nodeAffinityPreset.key "values" .Values.nodeAffinityPreset.values) | nindent 6 }}
  {{- end }}
  {{- if .Values.nodeSelector }}
  nodeSelector: {{- include "common.tplvalues.render" ( dict "value" .Values.nodeSelector "context" $) | nindent 4 }}
  {{- end }}
  {{- if .Values.tolerations }}
  tolerations: {{- include "common.tplvalues.render" (dict "value" .Values.tolerations "context" .) | nindent 4 }}
  {{- end }}
  {{- if .Values.priorityClassName }}
  priorityClassName: {{ .Values.priorityClassName | quote }}
  {{- end }}
  {{- if .Values.schedulerName }}
  schedulerName: {{ .Values.schedulerName | quote }}
  {{- end }}
  {{- if .Values.topologySpreadConstraints }}
  topologySpreadConstraints: {{- include "common.tplvalues.render" (dict "value" .Values.topologySpreadConstraints "context" .) | nindent 4 }}
  {{- end }}
  {{- if .Values.podSecurityContext.enabled }}
  securityContext: {{- include "common.compatibility.renderSecurityContext" (dict "secContext" .Values.podSecurityContext "context" $) | nindent 4 }}
  {{- end }}
  {{- if .Values.terminationGracePeriodSeconds }}
  terminationGracePeriodSeconds: {{ .Values.terminationGracePeriodSeconds }}
  {{- end }}
  {{- if .Values.initContainers }}
  initContainers: {{- include "common.tplvalues.render" (dict "value" .Values.initContainers "context" $) | nindent 4 }}
  {{- end }}
  containers:
    - name: envoy
      image: {{ include "envoy.image" . }}
      imagePullPolicy: {{ .Values.image.pullPolicy }}
      {{- if .Values.containerSecurityContext.enabled }}
      securityContext: {{- include "common.compatibility.renderSecurityContext" (dict "secContext" .Values.containerSecurityContext "context" $) | nindent 8 }}
      {{- end }}
      {{- if .Values.diagnosticMode.enabled }}
      command: {{- include "common.tplvalues.render" (dict "value" .Values.diagnosticMode.command "context" $) | nindent 8 }}
      {{- else if .Values.command }}
      command: {{- include "common.tplvalues.render" (dict "value" .Values.command "context" $) | nindent 8 }}
      {{- end }}
      {{- if .Values.diagnosticMode.enabled }}
      args: {{- include "common.tplvalues.render" (dict "value" .Values.diagnosticMode.args "context" $) | nindent 8 }}
      {{- else if .Values.args }}
      args: {{- include "common.tplvalues.render" (dict "value" .Values.args "context" $) | nindent 8 }}
      {{- else }}
      args:
        - --config-path
        - /etc/envoy/envoy.yaml
        {{- if not .Values.node.id }}
        - --service-node
        - $(POD_NAME)
        {{- end }}
        - --log-level
        - {{ .Values.logLevel | quote }}
        - --drain-time-s
        - {{ .Values.drainTimeSeconds | quote }}
        {{- if .Values.concurrency }}
        - --concurrency
        - {{ .Values.concurrency | quote }}
        {{- end }}
        {{- if .Values.image.debug }}
        - --component-log-level
        - config:debug,upstream:debug
        {{- end }}
      {{- end }}
      env:
        - name: POD_NAME
          valueFrom:
            fieldRef:
              apiVersion: v1
              fieldPath: metadata.name
        {{- if .Values.extraEnvVars }}
        {{- include "common.tplvalues.render" (dict "value" .Values.extraEnvVars "context" $) | nindent 8 }}
        {{- end }}
      {{- if or .Values.extraEnvVarsCM .Values.extraEnvVarsSecret }}
      envFrom:
        {{- if .Values.extraEnvVarsCM }}
        - configMapRef:
            name: {{ include "common.tplvalues.render" (dict "value" .Values.extraEnvVarsCM "context" $) }}
        {{- end }}
        {{- if .Values.extraEnvVarsSecret }}
        - secretRef:
            name: {{ include "common.tplvalues.render" (dict "value" .Values.extraEnvVarsSecret "context" $) }}
        {{- end }}
      {{- end }}
      {{- if .Values.resources }}
      resources: {{- toYaml .Values.resources | nindent 8 }}
      {{- else if ne .Values.resourcesPreset "none" }}
      resources: {{- include "common.resources.preset" (dict "type" .Values.resourcesPreset) | nindent 8 }}
      {{- end }}
      ports:
        - name: http
          containerPort: {{ .Values.containerPorts.http }}
          protocol: TCP
        - name: metrics
          containerPort: {{ .Values.containerPorts.metrics }}
          protocol: TCP
        {{- if .Values.extraContainerPorts }}
        {{- include "common.tplvalues.render" (dict "value" .Values.extraContainerPorts "context" $) | nindent 8 }}
        {{- end }}
      {{- if not .Values.diagnosticMode.enabled }}
      {{- if .Values.customLivenessProbe }}
      livenessProbe: {{- include "common.tplvalues.render" (dict "value" .Values.customLivenessProbe "context" $) | nindent 8 }}
      {{- else if .Values.livenessProbe.enabled }}
      livenessProbe: {{- include "common.tplvalues.render" (dict "value" (omit .Values.livenessProbe "enabled") "context" $) | nindent 8 }}
        httpGet:
          path: /healthz
          port: metrics
      {{- end }}
      {{- if .Values.customReadinessProbe }}
      readinessProbe: {{- include "common.tplvalues.render" (dict "value" .Values.customReadinessProbe "context" $) | nindent 8 }}
      {{- else if .Values.readinessProbe.enabled }}
      readinessProbe: {{- include "common.tplvalues.render" (dict "value" (omit .Values.readinessProbe "enabled") "context" $) | nindent 8 }}
        httpGet:
          path: /ready
          port: metrics
      {{- end }}
      {{- if .Values.customStartupProbe }}
      startupProbe: {{- include "common.tplvalues.render" (dict "value" .Values.customStartupProbe "context" $) | nindent 8 }}
      {{- else if .Values.startupProbe.enabled }}
      startupProbe: {{- include "common.tplvalues.render" (dict "value" (omit .Values.startupProbe "enabled") "context" $) | nindent 8 }}
        httpGet:
          path: /ready
          port: metrics
      {{- end }}
      {{- end }}
      {{- if .Values.lifecycleHooks }}
      lifecycle: {{- include "common.tplvalues.render" (dict "value" .Values.lifecycleHooks "context" $) | nindent 8 }}
      {{- else if and (gt (int .Values.preStopSleepSeconds) 0) (semverCompare ">=1.30-0" (include "common.capabilities.kubeVersion" .)) }}
      lifecycle:
        preStop:
          sleep:
            seconds: {{ int .Values.preStopSleepSeconds }}
      {{- end }}
      volumeMounts:
        {{- if .Values.persistence.enabled }}
        - name: logs
          mountPath: {{ .Values.persistence.mountPath }}
          {{- if .Values.persistence.subPath }}
          subPath: {{ .Values.persistence.subPath }}
          {{- end }}
        {{- end }}
        - name: envoy-config
          mountPath: /etc/envoy
          readOnly: true
        {{- if .Values.controlPlane.tls.enabled }}
        - name: certs
          mountPath: /certs
          readOnly: true
        {{- end }}
        - name: empty-dir
          mountPath: /tmp
          subPath: tmp-dir
        {{- if .Values.extraVolumeMounts }}
        {{- include "common.tplvalues.render" (dict "value" .Values.extraVolumeMounts "context" $) | nindent 8 }}
        {{- end }}
    {{- if .Values.sidecars }}
    {{- include "common.tplvalues.render" (dict "value" .Values.sidecars "context" $) | nindent 4 }}
    {{- end }}
  volumes:
    - name: envoy-config
      configMap:
        name: {{ include "envoy.configMapName" . }}
    {{- if .Values.controlPlane.tls.enabled }}
    - name: certs
      secret:
        secretName: {{ tpl .Values.controlPlane.tls.existingSecret . }}
        defaultMode: 0440
    {{- end }}
    - name: empty-dir
      emptyDir: {}
    {{- if and .Values.persistence.enabled .Values.persistence.existingClaim }}
    - name: logs
      persistentVolumeClaim:
        claimName: {{ tpl .Values.persistence.existingClaim . }}
    {{- end }}
    {{- if .Values.extraVolumes }}
    {{- include "common.tplvalues.render" (dict "value" .Values.extraVolumes "context" $) | nindent 4 }}
    {{- end }}
{{- end -}}
