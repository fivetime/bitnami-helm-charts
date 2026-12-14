{{/*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/* vim: set filetype=mustache: */}}

{{/*
Pod template of an entry, the same for Kubernetes and for isolated networks.
An isolated one also has keepalived, and placeholders that networks.py fills in.
{{ include "atstproxy.entry" (dict "isolated" false "context" $) }}
*/}}
{{- define "atstproxy.entry" -}}
{{- $ := .context -}}
{{- $v := $.Values -}}
{{- $isolated := .isolated -}}
{{- $place := ternary $v.networkEntry $v.cluster $isolated -}}
{{- $component := ternary "network-entry" "entry" $isolated -}}
{{- $fullname := include "common.names.fullname" $ -}}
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
  serviceAccountName: {{ include "atstproxy.serviceAccountName" $ }}
  automountServiceAccountToken: false
  enableServiceLinks: false
  terminationGracePeriodSeconds: {{ $place.terminationGracePeriodSeconds }}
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
  {{- if $v.initContainers }}
  initContainers: {{- include "common.tplvalues.render" (dict "value" $v.initContainers "context" $) | nindent 4 }}
  {{- end }}
  containers:
    - name: haproxy
      {{- include "atstproxy.container" (dict "container" $v.haproxy "context" $) | nindent 6 }}
      {{- if $v.diagnosticMode.enabled }}
      {{- include "atstproxy.diagnosticCommand" $ | nindent 6 }}
      {{- else }}
      # -W: the master process reloads on SIGUSR2
      command: ["haproxy", "-W", "-db", "-f", "/etc/entry/haproxy.cfg"]
      {{- end }}
      ports:
        - name: http
          containerPort: 80
        - name: https
          containerPort: 443
      {{- if not $isolated }}
      lifecycle:
        preStop:
          exec:
            command: ["sleep", {{ $v.cluster.preStopSleepSeconds | quote }}]
      {{- end }}
      {{- include "atstproxy.probes" (dict "container" $v.haproxy "handler" (dict "httpGet" (dict "path" "/alive" "port" 8404)) "context" $) | trim | nindent 6 }}
      volumeMounts:
        - name: config
          mountPath: /etc/entry
          readOnly: true
        - name: tls
          mountPath: /tls
          readOnly: true
        {{- if include "atstproxy.forwardTlsSecretName" $ }}
        - name: tls-forward
          mountPath: /tls-forward
          readOnly: true
        {{- end }}
        {{- if $v.haproxy.extraVolumeMounts }}
        {{- include "common.tplvalues.render" (dict "value" $v.haproxy.extraVolumeMounts "context" $) | nindent 8 }}
        {{- end }}
    - name: dnsmasq
      {{- include "atstproxy.container" (dict "container" $v.dnsmasq "context" $) | nindent 6 }}
      {{- if $v.diagnosticMode.enabled }}
      {{- include "atstproxy.diagnosticCommand" $ | nindent 6 }}
      {{- else }}
      # No answers before the rules exist: clients would cache the public addresses
      command:
        - sh
        - -c
        - until [ -e /rules/hosts ]; do sleep 1; done; exec dnsmasq --keep-in-foreground --log-facility=- --conf-file=/etc/entry/{{ ternary "dnsmasq-cached-hosts-only.conf" "dnsmasq.conf" (and $isolated $v.networkEntry.dnsCachedHostsOnly) }}
      {{- end }}
      ports:
        - name: dns
          containerPort: 53
          protocol: UDP
        - name: dns-tcp
          containerPort: 53
          protocol: TCP
      {{- if not $isolated }}
      lifecycle:
        preStop:
          exec:
            command: ["sleep", {{ $v.cluster.preStopSleepSeconds | quote }}]
      {{- end }}
      {{- include "atstproxy.probes" (dict "container" $v.dnsmasq "handler" (dict "exec" (dict "command" (list "timeout" "2" "nslookup" "health.invalid" "127.0.0.1"))) "context" $) | trim | nindent 6 }}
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
      {{- include "atstproxy.container" (dict "container" $v.sync "context" $) | nindent 6 }}
      {{- if $v.diagnosticMode.enabled }}
      {{- include "atstproxy.diagnosticCommand" $ | nindent 6 }}
      {{- else }}
      command: ["python3", "/etc/entry/sync.py"]
      {{- end }}
      env:
        - name: NAMESPACE
          value: {{ include "common.names.namespace" $ | quote }}
        - name: ATS_NAMESPACE
          value: {{ include "atstproxy.ats.namespace" $ | quote }}
        - name: REMAP_CONFIGMAP
          value: {{ include "atstproxy.ats.remapConfigMapName" $ | quote }}
        {{- if $isolated }}
        - name: ADDRESSES
          value: "__ADDRESSES__"
        {{- else }}
        - name: SERVICE
          value: {{ $fullname | quote }}
        {{- end }}
        {{- if include "atstproxy.ownCA" $ }}
        - name: CA_BUNDLE
          value: {{ include "atstproxy.caBundleName" $ | quote }}
        - name: CAS
          value: {{ include "atstproxy.caNames" $ | quote }}
        {{- range $v.tls.certManager.cas }}
        {{- if eq .name $v.tls.certManager.signingCA }}
        - name: PERMITTED_DOMAINS
          value: {{ join " " .permittedDomains | quote }}
        {{- end }}
        {{- end }}
        {{- end }}
        {{- if not $v.tls.existingSecret }}
        - name: CERTIFICATE
          value: {{ include "atstproxy.tlsSecretName" $ | quote }}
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
        {{- if include "atstproxy.forwardTlsSecretName" $ }}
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
        {{- if $v.sync.extraEnvVars }}
        {{- include "common.tplvalues.render" (dict "value" $v.sync.extraEnvVars "context" $) | nindent 8 }}
        {{- end }}
      volumeMounts:
        - name: config
          mountPath: /etc/entry
          readOnly: true
        - name: rules
          mountPath: /rules
        - name: tls-public
          mountPath: /tls
          readOnly: true
        {{- if include "atstproxy.forwardTlsSecretName" $ }}
        - name: tls-forward-public
          mountPath: /tls-forward
          readOnly: true
        {{- end }}
        {{- if include "atstproxy.ownCA" $ }}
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
      {{- include "atstproxy.container" (dict "container" $v.keepalived "extraResources" (dict (printf "ovs-cni.network.kubevirt.io/%s" $v.networkEntry.bridge) "1") "context" $) | nindent 6 }}
      {{- if $v.diagnosticMode.enabled }}
      {{- include "atstproxy.diagnosticCommand" $ | nindent 6 }}
      {{- else }}
      command: ["keepalived", "-n", "-l", "-D", "-P", "-f", "/etc/keepalived-entry/keepalived.conf"]
      {{- end }}
      volumeMounts:
        - name: config
          mountPath: /etc/entry
          readOnly: true
        - name: keepalived
          mountPath: /etc/keepalived-entry
          readOnly: true
        - name: run
          mountPath: /run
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
        secretName: {{ include "atstproxy.tlsSecretName" $ }}
    # Without the key
    - name: tls-public
      secret:
        secretName: {{ include "atstproxy.tlsSecretName" $ }}
        items:
          - key: tls.crt
            path: tls.crt
    {{- with include "atstproxy.forwardTlsSecretName" $ }}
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
    {{- if include "atstproxy.ownCA" $ }}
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
    {{- include "atstproxy.apiAccess" $ | nindent 4 }}
    {{- if $v.extraVolumes }}
    {{- include "common.tplvalues.render" (dict "value" $v.extraVolumes "context" $) | nindent 4 }}
    {{- end }}
{{- end -}}
