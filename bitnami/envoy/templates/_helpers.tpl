{{/*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/*
Return the proper Envoy image name
The distroless image cannot run the command of the diagnostic mode
*/}}
{{- define "envoy.image" -}}
{{- $image := .Values.image -}}
{{- if and .Values.diagnosticMode.enabled (not $image.digest) -}}
{{- $image = merge (dict "tag" ($image.tag | toString | replace "distroless-" "")) $image -}}
{{- end -}}
{{- include "common.images.image" (dict "imageRoot" $image "global" .Values.global) -}}
{{- end -}}

{{/*
Return the proper Docker Image Registry Secret Names
*/}}
{{- define "envoy.imagePullSecrets" -}}
{{- include "common.images.renderPullSecrets" (dict "images" (list .Values.image) "context" .) -}}
{{- end -}}

{{/*
Create the name of the service account to use
*/}}
{{- define "envoy.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
    {{- default (include "common.names.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
    {{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{/*
Name of the ConfigMap with the configuration of Envoy
*/}}
{{- define "envoy.configMapName" -}}
{{- if .Values.existingConfigMap -}}
    {{- tpl .Values.existingConfigMap . -}}
{{- else -}}
    {{- include "common.names.fullname" . -}}
{{- end -}}
{{- end -}}

{{/*
Name of the metrics service
*/}}
{{- define "envoy.metrics.fullname" -}}
{{- printf "%s-metrics" (include "common.names.fullname" . | trunc 55 | trimSuffix "-") -}}
{{- end -}}

{{/*
Name of the headless service of the StatefulSet
*/}}
{{- define "envoy.headless.fullname" -}}
{{- printf "%s-headless" (include "common.names.fullname" . | trunc 54 | trimSuffix "-") -}}
{{- end -}}

{{/*
API version of the Deployment or the StatefulSet
*/}}
{{- define "envoy.workload.apiVersion" -}}
{{- include (printf "common.capabilities.%s.apiVersion" (lower .Values.kind)) . -}}
{{- end -}}

{{/*
Host name or IP address of the control plane
*/}}
{{- define "envoy.controlPlane.host" -}}
{{- tpl (toString .Values.controlPlane.host) . -}}
{{- end -}}

{{/*
Name that the certificate of the control plane must have
*/}}
{{- define "envoy.controlPlane.serverName" -}}
{{- tpl (default .Values.controlPlane.host .Values.controlPlane.tls.serverName | toString) . -}}
{{- end -}}

{{/*
Return true if the name in the certificate of the control plane is an IP address
*/}}
{{- define "envoy.controlPlane.serverNameIsIP" -}}
{{- if regexMatch "^([0-9]+(\\.[0-9]+){3}|.*:.*)$" (include "envoy.controlPlane.serverName" .) -}}
true
{{- end -}}
{{- end -}}

{{/*
HTTP route of the listener for the probes and the metrics to the admin interface
*/}}
{{- define "envoy.adminRoute" -}}
match:
  path: {{ . }}
route:
  cluster: admin
{{- end -}}

{{/*
Return the address of the admin interface: a Unix socket or a port on 127.0.0.1
*/}}
{{- define "envoy.adminAddress" -}}
{{- if .Values.admin.socketPath -}}
pipe:
  path: {{ .Values.admin.socketPath | quote }}
  # {{ .Values.admin.socketMode }} in octal
  mode: {{ .Values.admin.socketMode | toString | toDecimal }}
{{- else -}}
socket_address:
  address: 127.0.0.1
  port_value: {{ .Values.containerPorts.admin }}
{{- end -}}
{{- end -}}

{{/*
Generated configuration of Envoy
*/}}
{{- define "envoy.configuration" -}}
admin:
  address: {{- include "envoy.adminAddress" . | nindent 4 }}
node:
  # The name of the pod replaces the ID, unless node.id is set
  id: {{ default (include "common.names.fullname" .) .Values.node.id | quote }}
  cluster: {{ default (include "common.names.fullname" .) .Values.node.cluster | quote }}
dynamic_resources:
  ads_config:
    api_type: {{ .Values.controlPlane.apiType }}
    transport_api_version: V3
    set_node_on_first_message_only: true
    grpc_services:
      - envoy_grpc:
          cluster_name: xds_cluster
  cds_config:
    resource_api_version: V3
    initial_fetch_timeout: {{ .Values.controlPlane.initialFetchTimeout }}
    ads: {}
  lds_config:
    resource_api_version: V3
    initial_fetch_timeout: {{ .Values.controlPlane.initialFetchTimeout }}
    ads: {}
static_resources:
  listeners:
    # The admin interface can stop Envoy, so only these paths are reachable from outside the pod
    - name: metrics
      address:
        socket_address:
          address: 0.0.0.0
          port_value: {{ .Values.containerPorts.metrics }}
      # The probes must also work when there are too many connections
      ignore_global_conn_limit: true
      bypass_overload_manager: true
      filter_chains:
        - filters:
            - name: envoy.filters.network.http_connection_manager
              typed_config:
                "@type": type.googleapis.com/envoy.extensions.filters.network.http_connection_manager.v3.HttpConnectionManager
                stat_prefix: metrics
                route_config:
                  virtual_hosts:
                    - name: metrics
                      domains: ["*"]
                      routes:
                        - match:
                            path: /healthz
                          direct_response:
                            status: 200
                        - {{- include "envoy.adminRoute" "/ready" | nindent 26 }}
                        - {{- include "envoy.adminRoute" "/stats/prometheus" | nindent 26 }}
                http_filters:
                  - name: envoy.filters.http.router
                    typed_config:
                      "@type": type.googleapis.com/envoy.extensions.filters.http.router.v3.Router
    {{- if .Values.extraStaticListeners }}
    {{- include "common.tplvalues.render" (dict "value" .Values.extraStaticListeners "context" .) | nindent 4 }}
    {{- end }}
  clusters:
    - name: xds_cluster
      type: {{ .Values.controlPlane.clusterType }}
      connect_timeout: {{ .Values.controlPlane.connectTimeout }}
      typed_extension_protocol_options:
        envoy.extensions.upstreams.http.v3.HttpProtocolOptions:
          "@type": type.googleapis.com/envoy.extensions.upstreams.http.v3.HttpProtocolOptions
          explicit_http_config:
            http2_protocol_options:
              connection_keepalive:
                interval: {{ .Values.controlPlane.keepalive.interval }}
                timeout: {{ .Values.controlPlane.keepalive.timeout }}
      load_assignment:
        cluster_name: xds_cluster
        endpoints:
          - lb_endpoints:
              - endpoint:
                  address:
                    socket_address:
                      address: {{ include "envoy.controlPlane.host" . | quote }}
                      port_value: {{ .Values.controlPlane.port }}
      {{- if .Values.controlPlane.tls.enabled }}
      transport_socket:
        name: envoy.transport_sockets.tls
        typed_config:
          "@type": type.googleapis.com/envoy.extensions.transport_sockets.tls.v3.UpstreamTlsContext
          {{- if not (include "envoy.controlPlane.serverNameIsIP" .) }}
          sni: {{ include "envoy.controlPlane.serverName" . | quote }}
          {{- end }}
          common_tls_context:
            alpn_protocols: ["h2"]
            # As a client, Envoy would not use more than TLS 1.2 by default
            tls_params:
              tls_minimum_protocol_version: {{ .Values.controlPlane.tls.minProtocolVersion }}
              tls_maximum_protocol_version: {{ .Values.controlPlane.tls.maxProtocolVersion }}
            {{- if .Values.controlPlane.tls.certFilename }}
            tls_certificate_sds_secret_configs:
              - name: xds_certificate
                sds_config:
                  resource_api_version: V3
                  path_config_source:
                    path: /etc/envoy/xds-certificate.yaml
            {{- end }}
            validation_context_sds_secret_config:
              name: xds_validation_context
              sds_config:
                resource_api_version: V3
                path_config_source:
                  path: /etc/envoy/xds-validation-context.yaml
      {{- end }}
    - name: admin
      type: STATIC
      connect_timeout: 1s
      load_assignment:
        cluster_name: admin
        endpoints:
          - lb_endpoints:
              - endpoint:
                  address: {{- include "envoy.adminAddress" . | nindent 20 }}
    {{- if .Values.extraStaticClusters }}
    {{- include "common.tplvalues.render" (dict "value" .Values.extraStaticClusters "context" .) | nindent 4 }}
    {{- end }}
{{- if .Values.overloadManager.enabled }}
overload_manager:
  resource_monitors:
    - name: envoy.resource_monitors.global_downstream_max_connections
      typed_config:
        "@type": type.googleapis.com/envoy.extensions.resource_monitors.downstream_connections.v3.DownstreamConnectionsConfig
        max_active_downstream_connections: {{ int64 .Values.overloadManager.maxActiveDownstreamConnections }}
{{- end }}
{{- end -}}

{{/*
Certificates for the connection to the control plane. Envoy only reloads certificates that come from
a secret discovery service, for which these files are enough
*/}}
{{- define "envoy.controlPlane.certificate" -}}
resources:
  - "@type": type.googleapis.com/envoy.extensions.transport_sockets.tls.v3.Secret
    name: xds_certificate
    tls_certificate:
      certificate_chain:
        filename: {{ printf "/certs/%s" .Values.controlPlane.tls.certFilename }}
      private_key:
        filename: {{ printf "/certs/%s" .Values.controlPlane.tls.certKeyFilename }}
      watched_directory:
        path: /certs
{{- end -}}

{{- define "envoy.controlPlane.validationContext" -}}
resources:
  - "@type": type.googleapis.com/envoy.extensions.transport_sockets.tls.v3.Secret
    name: xds_validation_context
    validation_context:
      trusted_ca:
        filename: {{ printf "/certs/%s" .Values.controlPlane.tls.certCAFilename }}
      watched_directory:
        path: /certs
      match_typed_subject_alt_names:
        - san_type: {{ ternary "IP_ADDRESS" "DNS" (not (empty (include "envoy.controlPlane.serverNameIsIP" .))) }}
          matcher:
            exact: {{ include "envoy.controlPlane.serverName" . | quote }}
{{- end -}}

{{/*
Compile all warnings into a single message, and call fail.
*/}}
{{- define "envoy.validateValues" -}}
{{- $messages := list -}}
{{- $messages = append $messages (include "envoy.validateValues.kind" .) -}}
{{- $messages = append $messages (include "envoy.validateValues.persistence" .) -}}
{{- $messages = append $messages (include "envoy.validateValues.controlPlane" .) -}}
{{- $messages = append $messages (include "envoy.validateValues.tls" .) -}}
{{- $messages = append $messages (include "envoy.validateValues.admin" .) -}}
{{- $messages = append $messages (include "envoy.validateValues.logLevel" .) -}}
{{- $messages = append $messages (include "envoy.validateValues.preStop" .) -}}
{{- $messages = append $messages (include "envoy.validateValues.hpa" .) -}}
{{- $messages = append $messages (include "envoy.validateValues.pdb" .) -}}
{{- $messages = without $messages "" -}}
{{- $message := join "\n" $messages -}}
{{- if $message -}}
{{- printf "\nVALUES VALIDATION:\n%s" $message | fail -}}
{{- end -}}
{{- end -}}

{{/* Validate values of Envoy - Deployment or StatefulSet */}}
{{- define "envoy.validateValues.kind" -}}
{{- $strategy := .Values.updateStrategy | default dict -}}
{{- if eq .Values.kind "Deployment" -}}
{{- if not (has $strategy.type (list nil "RollingUpdate" "Recreate")) }}
envoy: updateStrategy.type
    Allowed values for a Deployment are RollingUpdate and Recreate.
{{- end -}}
{{- else if eq .Values.kind "StatefulSet" -}}
{{- if not (has $strategy.type (list nil "RollingUpdate" "OnDelete")) }}
envoy: updateStrategy.type
    Allowed values for a StatefulSet are RollingUpdate and OnDelete.
{{- end -}}
{{- if hasKey ($strategy.rollingUpdate | default dict) "maxSurge" }}
envoy: updateStrategy.rollingUpdate.maxSurge
    A StatefulSet has no maxSurge.
{{- end -}}
{{- if not (has .Values.podManagementPolicy (list "Parallel" "OrderedReady")) }}
envoy: podManagementPolicy
    Allowed values are Parallel and OrderedReady.
{{- end -}}
{{- /* The pods have a label with this name and a hash of 10 characters */}}
{{- if gt (len (include "common.names.fullname" .)) 52 }}
envoy: fullnameOverride
    The name {{ include "common.names.fullname" . }} is too long for a StatefulSet. It can have 52 characters.
{{- end -}}
{{- else }}
envoy: kind
    Allowed values are Deployment and StatefulSet.
{{- end -}}
{{- end -}}

{{/* Validate values of Envoy - Persistence */}}
{{- define "envoy.validateValues.persistence" -}}
{{- if .Values.persistence.enabled -}}
{{- if ne .Values.kind "StatefulSet" }}
envoy: persistence.enabled
    Only the pods of a StatefulSet have a volume of their own. Set kind to StatefulSet.
{{- end -}}
{{- if and .Values.persistence.existingClaim (or .Values.autoscaling.hpa.enabled (gt (int .Values.replicaCount) 1)) }}
envoy: persistence.existingClaim
    All replicas would write to the same files. Set replicaCount to 1 without HPA, or leave it empty.
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of Envoy - Control plane */}}
{{- define "envoy.validateValues.controlPlane" -}}
{{- if not .Values.existingConfigMap -}}
{{- if not .Values.controlPlane.host }}
envoy: controlPlane.host
    The address of the xDS control plane is required, unless existingConfigMap is set.
{{- end -}}
{{- if not (has .Values.controlPlane.apiType (list "DELTA_GRPC" "GRPC")) }}
envoy: controlPlane.apiType
    Allowed values are DELTA_GRPC and GRPC.
{{- end -}}
{{- if not (has .Values.controlPlane.clusterType (list "STRICT_DNS" "LOGICAL_DNS")) }}
envoy: controlPlane.clusterType
    Allowed values are STRICT_DNS and LOGICAL_DNS.
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of Envoy - TLS */}}
{{- define "envoy.validateValues.tls" -}}
{{- if .Values.controlPlane.tls.enabled -}}
{{- if not .Values.controlPlane.tls.existingSecret }}
envoy: controlPlane.tls.existingSecret
    A Secret with the CA certificate of the control plane is required for TLS.
{{- end -}}
{{- if not .Values.controlPlane.tls.certCAFilename }}
envoy: controlPlane.tls.certCAFilename
    The key of the CA certificate is required for TLS.
{{- end -}}
{{- if ne (empty .Values.controlPlane.tls.certFilename) (empty .Values.controlPlane.tls.certKeyFilename) }}
envoy: controlPlane.tls.certFilename, controlPlane.tls.certKeyFilename
    Set both for mutual TLS, or none of them.
{{- end -}}
{{- $versions := list "TLSv1_2" "TLSv1_3" -}}
{{- $min := .Values.controlPlane.tls.minProtocolVersion -}}
{{- $max := .Values.controlPlane.tls.maxProtocolVersion -}}
{{- if or (not (has $min $versions)) (not (has $max $versions)) }}
envoy: controlPlane.tls.minProtocolVersion, controlPlane.tls.maxProtocolVersion
    Allowed values are TLSv1_2 and TLSv1_3.
{{- else if and (eq $min "TLSv1_3") (eq $max "TLSv1_2") }}
envoy: controlPlane.tls.minProtocolVersion, controlPlane.tls.maxProtocolVersion
    The lowest version is higher than the highest one.
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of Envoy - Admin interface */}}
{{- define "envoy.validateValues.admin" -}}
{{- if and .Values.admin.socketPath (not .Values.existingConfigMap) -}}
{{- if or (not (hasPrefix "/" .Values.admin.socketPath)) (gt (len .Values.admin.socketPath) 107) }}
envoy: admin.socketPath
    It must be an absolute path of at most 107 characters.
{{- end -}}
{{- /* Without quotes, YAML reads 0660 as the decimal number 432 */}}
{{- if not (and (kindIs "string" .Values.admin.socketMode) (regexMatch "^0[0-7]{3}$" (toString .Values.admin.socketMode))) }}
envoy: admin.socketMode
    It must be an octal mode in quotes, for example "0600".
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of Envoy - Log level */}}
{{- define "envoy.validateValues.logLevel" -}}
{{- if not (has .Values.logLevel (list "trace" "debug" "info" "warning" "error" "critical" "off")) }}
envoy: logLevel
    Allowed values are trace, debug, info, warning, error, critical and off.
{{- end -}}
{{- end -}}

{{/* Validate values of Envoy - Time to stop */}}
{{- define "envoy.validateValues.preStop" -}}
{{- if and (not .Values.lifecycleHooks) .Values.terminationGracePeriodSeconds (ge (int .Values.preStopSleepSeconds) (int .Values.terminationGracePeriodSeconds)) }}
envoy: preStopSleepSeconds
    It must be lower than terminationGracePeriodSeconds.
{{- end -}}
{{- end -}}

{{/* Validate values of Envoy - HPA */}}
{{- define "envoy.validateValues.hpa" -}}
{{- if and .Values.autoscaling.hpa.enabled (not .Values.autoscaling.hpa.targetCPU) (not .Values.autoscaling.hpa.targetMemory) }}
envoy: autoscaling.hpa
    Set targetCPU, targetMemory or both.
{{- end -}}
{{- end -}}

{{/* Validate values of Envoy - PDB */}}
{{- define "envoy.validateValues.pdb" -}}
{{- if and .Values.pdb.create .Values.pdb.minAvailable .Values.pdb.maxUnavailable }}
envoy: pdb
    Set minAvailable or maxUnavailable, not both.
{{- end -}}
{{- end -}}
