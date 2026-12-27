{{/*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/* vim: set filetype=mustache: */}}

{{/*
Pod template of an entry, the same for Kubernetes and for isolated networks.
An isolated one also has keepalived, and placeholders that networks.py fills in.
{{ include "ats-tproxy.entry" (dict "isolated" false "context" $) }}
*/}}
{{- define "ats-tproxy.entry" -}}
{{- $ := .context -}}
{{- $v := $.Values -}}
{{- $isolated := .isolated -}}
{{- $place := ternary $v.networkEntry $v.cluster $isolated -}}
{{- $component := ternary "network-entry" "entry" $isolated -}}
{{- $fullname := include "common.names.fullname" $ -}}
{{- /* Until the load balancer no longer uses the pod. In an isolated network the VIP moves at once */ -}}
{{- $lifecycle := ternary (dict) (dict "preStop" (dict "exec" (dict "command" (list "sleep" ($v.cluster.preStopSleepSeconds | toString))))) $isolated -}}
{{- $podLabels := include "common.tplvalues.merge" (dict "values" (list $place.podLabels $v.commonLabels) "context" $) -}}
metadata:
  labels: {{- include "common.labels.standard" (dict "customLabels" $podLabels "context" $) | nindent 4 }}
    app.kubernetes.io/component: {{ $component }}
    ats-tproxy/serves: hosts
    {{- if $isolated }}
    ats-networks/network: __NETWORK__
    {{- end }}
  annotations:
    checksum/config: {{ include (print $.Template.BasePath "/configmap.yaml") $ | sha256sum }}
    {{- if $place.podAnnotations }}
    {{- include "common.tplvalues.render" (dict "value" $place.podAnnotations "context" $) | nindent 4 }}
    {{- end }}
spec:
  {{- $images := list $v.haproxy.image $v.dnsmasq.image $v.sync.image }}
  {{- if $isolated }}
  {{- $images = append $images $v.keepalived.image }}
  {{- end }}
  {{- include "common.images.renderPullSecrets" (dict "images" $images "context" $) | nindent 2 }}
  serviceAccountName: {{ include "ats-tproxy.serviceAccountName" $ }}
  automountServiceAccountToken: false
  enableServiceLinks: false
  terminationGracePeriodSeconds: {{ $place.terminationGracePeriodSeconds }}
  {{- if $v.hostAliases }}
  hostAliases: {{- include "common.tplvalues.render" (dict "value" $v.hostAliases "context" $) | nindent 4 }}
  {{- end }}
  # The sync container signals dnsmasq and haproxy
  shareProcessNamespace: true
  {{- if $v.podSecurityContext.enabled }}
  securityContext: {{- include "common.compatibility.renderSecurityContext" (dict "secContext" $v.podSecurityContext "context" $) | nindent 4 }}
  {{- end }}
  {{- if $place.affinity }}
  affinity: {{- include "common.tplvalues.render" (dict "value" $place.affinity "context" $) | nindent 4 }}
  {{- else }}
  affinity:
    {{- if $isolated }}
    podAntiAffinity: {{- include "common.affinities.pods" (dict "type" "hard" "customLabels" $podLabels "extraMatchLabels" (dict "ats-networks/network" "__NETWORK__") "context" $) | nindent 6 }}
    {{- else }}
    podAffinity: {{- include "common.affinities.pods" (dict "type" $place.podAffinityPreset "component" $component "customLabels" $podLabels "context" $) | nindent 6 }}
    podAntiAffinity: {{- include "common.affinities.pods" (dict "type" $place.podAntiAffinityPreset "component" $component "customLabels" $podLabels "context" $) | nindent 6 }}
    {{- end }}
    nodeAffinity: {{- include "common.affinities.nodes" (dict "type" $place.nodeAffinityPreset.type "key" $place.nodeAffinityPreset.key "values" $place.nodeAffinityPreset.values) | nindent 6 }}
  {{- end }}
  {{- if $place.nodeSelector }}
  nodeSelector: {{- include "common.tplvalues.render" (dict "value" $place.nodeSelector "context" $) | nindent 4 }}
  {{- end }}
  {{- if $place.tolerations }}
  tolerations: {{- include "common.tplvalues.render" (dict "value" $place.tolerations "context" $) | nindent 4 }}
  {{- end }}
  {{- if $place.topologySpreadConstraints }}
  topologySpreadConstraints: {{- include "common.tplvalues.render" (dict "value" $place.topologySpreadConstraints "context" $) | nindent 4 }}
  {{- end }}
  {{- if $place.priorityClassName }}
  priorityClassName: {{ $place.priorityClassName | quote }}
  {{- end }}
  {{- if $place.schedulerName }}
  schedulerName: {{ $place.schedulerName | quote }}
  {{- end }}
  {{- if $place.runtimeClassName }}
  runtimeClassName: {{ $place.runtimeClassName | quote }}
  {{- end }}
  {{- if $v.initContainers }}
  initContainers: {{- include "common.tplvalues.render" (dict "value" $v.initContainers "context" $) | nindent 4 }}
  {{- end }}
  containers:
    - name: haproxy
      # -W: the master process reloads on SIGUSR2
      {{- include "ats-tproxy.container" (dict "container" $v.haproxy "command" (list "haproxy" "-W" "-db" "-f" "/etc/entry/haproxy.cfg") "lifecycle" $lifecycle "context" $) | nindent 6 }}
      ports:
        - name: http
          containerPort: 80
        - name: https
          containerPort: 443
        {{- if $v.metrics.enabled }}
        - name: http-metrics
          containerPort: 8404
        {{- end }}
      {{- include "ats-tproxy.probes" (dict "container" $v.haproxy "handler" (dict "httpGet" (dict "path" "/alive" "port" 8404)) "context" $) | trim | nindent 6 }}
      volumeMounts:
        - name: config
          mountPath: /etc/entry
          readOnly: true
        - name: tls
          mountPath: /tls
          readOnly: true
        {{- if include "ats-tproxy.forwardTlsSecretName" $ }}
        - name: tls-forward
          mountPath: /tls-forward
          readOnly: true
        {{- end }}
        {{- if $v.haproxy.extraVolumeMounts }}
        {{- include "common.tplvalues.render" (dict "value" $v.haproxy.extraVolumeMounts "context" $) | nindent 8 }}
        {{- end }}
    - name: dnsmasq
      # No answers before the rules exist: clients would cache the public addresses
      {{- $start := "until [ -e /rules/hosts ]; do sleep 1; done; exec dnsmasq --keep-in-foreground --log-facility=- --conf-file=/etc/entry/" }}
      {{- $file := ternary "dnsmasq-cached-hosts-only.conf" "dnsmasq.conf" (and $isolated $v.networkEntry.dnsCachedHostsOnly) }}
      {{- include "ats-tproxy.container" (dict "container" $v.dnsmasq "command" (list "sh" "-c" (print $start $file)) "lifecycle" $lifecycle "context" $) | nindent 6 }}
      ports:
        - name: dns
          containerPort: 53
          protocol: UDP
        - name: dns-tcp
          containerPort: 53
          protocol: TCP
      {{- include "ats-tproxy.probes" (dict "container" $v.dnsmasq "handler" (dict "exec" (dict "command" (list "timeout" "2" "nslookup" "health.invalid" "127.0.0.1"))) "context" $) | trim | nindent 6 }}
      volumeMounts:
        - name: config
          mountPath: /etc/entry
          readOnly: true
        - name: rules
          mountPath: /rules
          readOnly: true
        {{- if $v.dnsmasq.extraVolumeMounts }}
        {{- include "common.tplvalues.render" (dict "value" $v.dnsmasq.extraVolumeMounts "context" $) | nindent 8 }}
        {{- end }}
    - name: sync
      {{- $env := include "ats-tproxy.sync.env" (dict "isolated" $isolated "context" $) }}
      {{- include "ats-tproxy.container" (dict "container" $v.sync "command" (list "python3" "/etc/entry/sync.py") "env" $env "context" $) | nindent 6 }}
      {{- include "ats-tproxy.probes" (dict "container" $v.sync "handler" (include "ats-tproxy.heartbeat" (dict "file" "/rules/heartbeat" "minutes" 5) | fromYaml) "context" $) | trim | nindent 6 }}
      volumeMounts:
        - name: config
          mountPath: /etc/entry
          readOnly: true
        - name: rules
          mountPath: /rules
        - name: tls-public
          mountPath: /tls
          readOnly: true
        {{- if include "ats-tproxy.forwardTlsSecretName" $ }}
        - name: tls-forward-public
          mountPath: /tls-forward
          readOnly: true
        {{- end }}
        {{- if include "ats-tproxy.ownCA" $ }}
        - name: cas-public
          mountPath: /cas
          readOnly: true
        {{- end }}
        - name: api-access
          mountPath: /var/run/secrets/kubernetes.io/serviceaccount
          readOnly: true
        {{- if $v.sync.extraVolumeMounts }}
        {{- include "common.tplvalues.render" (dict "value" $v.sync.extraVolumeMounts "context" $) | nindent 8 }}
        {{- end }}
    {{- if $isolated }}
    - name: keepalived
      {{- include "ats-tproxy.container" (dict "container" $v.keepalived "extraResources" (dict (printf "ovs-cni.network.kubevirt.io/%s" $v.networkEntry.bridge) "1") "command" (list "keepalived" "-n" "-l" "-D" "-P" "-f" "/etc/keepalived-entry/keepalived.conf") "context" $) | nindent 6 }}
      {{- include "ats-tproxy.probes" (dict "container" $v.keepalived "handler" (include "ats-tproxy.heartbeat" (dict "file" "/run/heartbeat" "minutes" 2) | fromYaml) "context" $) | trim | nindent 6 }}
      volumeMounts:
        - name: config
          mountPath: /etc/entry
          readOnly: true
        - name: keepalived
          mountPath: /etc/keepalived-entry
          readOnly: true
        - name: run
          mountPath: /run
        {{- if $v.keepalived.extraVolumeMounts }}
        {{- include "common.tplvalues.render" (dict "value" $v.keepalived.extraVolumeMounts "context" $) | nindent 8 }}
        {{- end }}
    {{- end }}
    {{- if $v.sidecars }}
    {{- include "common.tplvalues.render" (dict "value" $v.sidecars "context" $) | nindent 4 }}
    {{- end }}
  volumes:
    - name: config
      configMap:
        name: {{ $fullname }}
    - name: tls
      secret:
        secretName: {{ include "ats-tproxy.tlsSecretName" $ }}
    # Without the key
    - name: tls-public
      secret:
        secretName: {{ include "ats-tproxy.tlsSecretName" $ }}
        items:
          - key: tls.crt
            path: tls.crt
    {{- with include "ats-tproxy.forwardTlsSecretName" $ }}
    - name: tls-forward
      secret:
        secretName: {{ . }}
    - name: tls-forward-public
      secret:
        secretName: {{ . }}
        items:
          - key: tls.crt
            path: tls.crt
    {{- end }}
    {{- if include "ats-tproxy.ownCA" $ }}
    - name: cas-public
      projected:
        sources:
          {{- range $v.tls.certManager.cas }}
          - secret:
              name: {{ $fullname }}-{{ .name }}
              # A new CA needs a moment. Its certificate shows up here later
              optional: true
              items:
                - key: tls.crt
                  path: {{ .name }}.crt
          {{- end }}
    {{- end }}
    - name: rules
      emptyDir: {}
    {{- if $isolated }}
    - name: keepalived
      configMap:
        name: __CONFIGMAP__
        items:
          - key: keepalived-__SLOT__.conf
            path: keepalived.conf
    - name: run
      emptyDir: {}
    {{- end }}
    {{- include "ats-tproxy.apiAccess" $ | nindent 4 }}
    {{- if $v.extraVolumes }}
    {{- include "common.tplvalues.render" (dict "value" $v.extraVolumes "context" $) | nindent 4 }}
    {{- end }}
{{- end -}}

{{/*
Environment of the sync container
{{ include "ats-tproxy.sync.env" (dict "isolated" false "context" $) }}
*/}}
{{- define "ats-tproxy.sync.env" -}}
{{- $ := .context -}}
{{- $v := $.Values -}}
{{- $isolated := .isolated -}}
{{- $fullname := include "common.names.fullname" $ -}}
- name: NAMESPACE
  value: {{ include "common.names.namespace" $ | quote }}
- name: ATS_NAMESPACE
  value: {{ include "ats-tproxy.ats.namespace" $ | quote }}
- name: REMAP_CONFIGMAP
  value: {{ include "ats-tproxy.ats.remapConfigMapName" $ | quote }}
{{- if $isolated }}
- name: ADDRESSES
  value: "__ADDRESSES__"
{{- else }}
- name: SERVICE
  value: {{ $fullname | quote }}
{{- end }}
{{- if include "ats-tproxy.ownCA" $ }}
- name: CA_BUNDLE
  value: {{ include "ats-tproxy.caBundleName" $ | quote }}
- name: CAS
  value: {{ include "ats-tproxy.caNames" $ | quote }}
{{- range $v.tls.certManager.cas }}
{{- if eq .name $v.tls.certManager.signingCA }}
- name: PERMITTED_DOMAINS
  value: {{ join " " .permittedDomains | quote }}
{{- end }}
{{- end }}
{{- end }}
{{- if not $v.tls.existingSecret }}
- name: CERTIFICATE
  value: {{ include "ats-tproxy.tlsSecretName" $ | quote }}
{{- end }}
- name: PEERS
  value: {{ printf "%s-peers.%s.svc.%s" $fullname (include "common.names.namespace" $) $v.clusterDomain | quote }}
{{- if $v.passthrough }}
- name: PASSTHROUGH
  value: {{ range $i, $_ := $v.passthrough }}{{ if $i }} {{ end }}{{ .host }}{{ end }}
{{- end }}
{{- if $v.forward }}
- name: FORWARD
  value: {{ range $i, $_ := $v.forward }}{{ if $i }} {{ end }}{{ .host }}{{ end }}
{{- end }}
{{- if include "ats-tproxy.forwardTlsSecretName" $ }}
- name: FORWARD_CERTIFICATE_FILE
  value: /tls-forward/tls.crt
{{- end }}
- name: ALLOW_HTTP_ORIGINS
  value: {{ $v.ats.allowHttpOrigins | quote }}
- name: SETTLE_SECONDS
  value: {{ $v.ats.settleSeconds | quote }}
- name: CLUSTER_DOMAIN
  value: {{ $v.clusterDomain | quote }}
# Machines of an isolated network have no business with the names of the cluster
- name: FORWARD_CLUSTER_DOMAIN
  value: {{ not $isolated | quote }}
{{- end -}}

{{/*
Handler of a probe that fails when a program has not touched its file for some minutes
{{ include "ats-tproxy.heartbeat" (dict "file" "/rules/heartbeat" "minutes" 5) }}
*/}}
{{- define "ats-tproxy.heartbeat" -}}
exec:
  command:
    - sh
    - -c
    - test -n "$(find {{ .file }} -mmin -{{ .minutes }})"
{{- end -}}
