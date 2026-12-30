{{- /*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/*
Return the proper OVN image name
*/}}
{{- define "ovn-chassis.image" -}}
{{- include "common.images.image" (dict "imageRoot" .Values.image "global" .Values.global) -}}
{{- end -}}

{{/*
Return the proper Open vSwitch image name
*/}}
{{- define "ovn-chassis.openvswitch.image" -}}
{{- include "common.images.image" (dict "imageRoot" .Values.openvswitch.image "global" .Values.global) -}}
{{- end -}}

{{/*
Return the proper Docker Image Registry Secret Names
*/}}
{{- define "ovn-chassis.imagePullSecrets" -}}
{{- include "common.images.renderPullSecrets" (dict "images" (list .Values.image .Values.openvswitch.image) "context" $) -}}
{{- end -}}

{{/*
Create the name of the service account to use
*/}}
{{- define "ovn-chassis.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
    {{ default (include "common.names.fullname" .) .Values.serviceAccount.name }}
{{- else -}}
    {{ default "default" .Values.serviceAccount.name }}
{{- end -}}
{{- end -}}

{{/*
Name of the ConfigMap with the scripts
*/}}
{{- define "ovn-chassis.scriptsName" -}}
{{- printf "%s-scripts" (include "common.names.fullname" .) -}}
{{- end -}}

{{/*
Name of the secret with the certificates
*/}}
{{- define "ovn-chassis.tlsSecretName" -}}
{{- if .Values.ovn.tls.existingSecret -}}
    {{- tpl .Values.ovn.tls.existingSecret . -}}
{{- else -}}
    {{- printf "%s-tls" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
Addresses of a database as Open vSwitch expects them, without the slashes of a URL
{{ include "ovn-chassis.address" (dict "address" .Values.ovn.southbound.address "context" $) }}
*/}}
{{- define "ovn-chassis.address" -}}
{{- tpl .address .context | replace "//" "" | replace " " "" -}}
{{- end -}}

{{/*
Value of ovn-bridge-mappings
*/}}
{{- define "ovn-chassis.bridgeMappings" -}}
{{- .Values.ovn.provider.bridgeMappings | default (printf "%s:%s" .Values.ovn.provider.physicalNetwork .Values.ovn.provider.bridge) -}}
{{- end -}}

{{/*
Value of ovn-cms-options. It can be empty
*/}}
{{- define "ovn-chassis.cmsOptions" -}}
{{- $options := list -}}
{{- if .Values.ovn.gateway.enabled -}}
{{- $options = append $options "enable-chassis-as-gw" -}}
{{- end -}}
{{- if .Values.ovn.availabilityZones -}}
{{- $options = append $options (printf "availability-zones=%s" .Values.ovn.availabilityZones) -}}
{{- end -}}
{{- if .Values.ovn.extraCMSOptions -}}
{{- $options = append $options .Values.ovn.extraCMSOptions -}}
{{- end -}}
{{- join "," $options -}}
{{- end -}}

{{/*
Quote a value for bash
{{ include "ovn-chassis.shellQuote" .Values.path.to.the.value }}
*/}}
{{- define "ovn-chassis.shellQuote" -}}
'{{ toString . | replace "'" "'\\''" }}'
{{- end -}}

{{/*
Environment variables of all containers. The tools of Open vSwitch also read OVS_RUNDIR
*/}}
{{- define "ovn-chassis.env" -}}
- name: OVS_RUNDIR
  value: {{ .Values.openvswitch.runPath | quote }}
{{- if .Values.extraEnvVars }}
{{ include "common.tplvalues.render" (dict "value" .Values.extraEnvVars "context" $) }}
{{- end }}
{{- end -}}

{{/*
Additional sources of environment variables of all containers
*/}}
{{- define "ovn-chassis.envFrom" -}}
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
{{- end -}}

{{/*
Volume mounts of all containers
*/}}
{{- define "ovn-chassis.volumeMounts" -}}
- name: empty-dir
  mountPath: /tmp
  subPath: tmp-dir
- name: scripts
  mountPath: /opt/ovn
  readOnly: true
- name: ovs-run
  mountPath: {{ .Values.openvswitch.runPath | quote }}
{{- if .Values.extraVolumeMounts }}
{{ include "common.tplvalues.render" (dict "value" .Values.extraVolumeMounts "context" $) }}
{{- end }}
{{- end -}}

{{/*
Resources of the containers of Open vSwitch
*/}}
{{- define "ovn-chassis.openvswitch.resources" -}}
{{- if .Values.openvswitch.resources }}
resources: {{- toYaml .Values.openvswitch.resources | nindent 2 }}
{{- else if ne .Values.openvswitch.resourcesPreset "none" }}
resources: {{- include "common.resources.preset" (dict "type" .Values.openvswitch.resourcesPreset) | nindent 2 }}
{{- end }}
{{- end -}}

{{/*
Compile all validation errors into a single message
*/}}
{{- define "ovn-chassis.validateValues" -}}
{{- $messages := list -}}
{{- $messages = append $messages (include "ovn-chassis.validateValues.addresses" .) -}}
{{- $messages = append $messages (include "ovn-chassis.validateValues.tls" .) -}}
{{- $messages = append $messages (include "ovn-chassis.validateValues.encapsulation" .) -}}
{{- $messages = append $messages (include "ovn-chassis.validateValues.gateway" .) -}}
{{- $messages = append $messages (include "ovn-chassis.validateValues.paths" .) -}}
{{- $messages = without $messages "" -}}
{{- if $messages -}}
{{- printf "\nVALUES VALIDATION:\n%s" (join "\n" $messages) | fail -}}
{{- end -}}
{{- end -}}

{{/* Validate values of OVN Chassis - Addresses */}}
{{- define "ovn-chassis.validateValues.addresses" -}}
{{- if not .Values.ovn.southbound.address }}
ovn-chassis: ovn.southbound.address
    The address of the southbound database is required, e.g. tcp:192.0.2.1:6642.
{{- end -}}
{{- range $name := list "southbound" "northbound" -}}
{{- $value := (get $.Values.ovn $name).address -}}
{{- if $value -}}
{{- range $address := splitList "," (include "ovn-chassis.address" (dict "address" $value "context" $)) -}}
{{- if not (regexMatch "^(tcp|ssl):([^:]+|\\[[0-9A-Fa-f:.]+\\]):[0-9]+$" $address) }}
ovn-chassis: ovn.{{ $name }}.address
    "{{ $address }}" must have the format tcp:HOST:PORT or ssl:HOST:PORT.
{{- else if and (eq $name "southbound") (ne (hasPrefix "ssl:" $address) $.Values.ovn.tls.enabled) }}
ovn-chassis: ovn.{{ $name }}.address
    {{ ternary "With ovn.tls.enabled=true, the address must start with ssl:" "An address with ssl: needs ovn.tls.enabled=true" $.Values.ovn.tls.enabled }} ({{ $address }}).
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of OVN Chassis - TLS */}}
{{- define "ovn-chassis.validateValues.tls" -}}
{{- $tls := .Values.ovn.tls -}}
{{- if $tls.enabled -}}
{{- if and $tls.existingSecret $tls.nodeCertificates }}
ovn-chassis: ovn.tls.existingSecret, ovn.tls.nodeCertificates
    Set only one of them.
{{- else if not (or $tls.existingSecret $tls.nodeCertificates) }}
ovn-chassis: ovn.tls.existingSecret, ovn.tls.nodeCertificates
    One of them is required for TLS.
{{- end -}}
{{- if and $tls.nodeCertificates (not $tls.caCertificate) }}
ovn-chassis: ovn.tls.caCertificate
    The certificate authority is required with ovn.tls.nodeCertificates.
{{- end -}}
{{- range $node, $pair := $tls.nodeCertificates -}}
{{- if not (and $pair.cert $pair.key) }}
ovn-chassis: ovn.tls.nodeCertificates.{{ $node }}
    The keys "cert" and "key" are required.
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of OVN Chassis - Encapsulation */}}
{{- define "ovn-chassis.validateValues.encapsulation" -}}
{{- if not (regexMatch "^(geneve|vxlan)(,(geneve|vxlan))?$" .Values.ovn.encapType) }}
ovn-chassis: ovn.encapType
    Must be geneve, vxlan or both separated by a comma.
{{- end -}}
{{- end -}}

{{/* Validate values of OVN Chassis - Gateway */}}
{{- define "ovn-chassis.validateValues.gateway" -}}
{{- if and .Values.ovn.gateway.enabled (not .Values.ovn.provider.createBridge) (not .Values.ovn.provider.bridgeMappings) }}
ovn-chassis: ovn.gateway.enabled
    Without the bridge to the external network, the traffic of the routers is lost. Set
    ovn.provider.createBridge=true, or create the bridge {{ .Values.ovn.provider.bridge }} on all nodes and confirm it with
    ovn.provider.bridgeMappings={{ .Values.ovn.provider.physicalNetwork }}:{{ .Values.ovn.provider.bridge }}.
{{- end -}}
{{- if and .Values.ovn.provider.interface (not .Values.ovn.provider.createBridge) }}
ovn-chassis: ovn.provider.interface
    This needs ovn.provider.createBridge=true.
{{- end -}}
{{- end -}}

{{/* Validate values of OVN Chassis - Paths */}}
{{- define "ovn-chassis.validateValues.paths" -}}
{{- range $name := list "dbPath" "runPath" -}}
{{- if not (hasPrefix "/" (get $.Values.openvswitch $name)) }}
ovn-chassis: openvswitch.{{ $name }}
    An absolute path is required.
{{- end -}}
{{- end -}}
{{- end -}}
