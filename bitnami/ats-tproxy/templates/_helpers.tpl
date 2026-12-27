{{/*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/* vim: set filetype=mustache: */}}

{{/*
Namespace of Traffic Server
*/}}
{{- define "ats-tproxy.ats.namespace" -}}
{{- tpl .Values.ats.namespace . | default (include "common.names.namespace" .) -}}
{{- end -}}

{{/*
ConfigMap with the rules of Traffic Server
*/}}
{{- define "ats-tproxy.ats.remapConfigMapName" -}}
{{- tpl .Values.ats.remapConfigMap . | default (printf "%s-remap" .Values.ats.name) -}}
{{- end -}}

{{/*
ServiceAccount of the entries
*/}}
{{- define "ats-tproxy.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
    {{ default (include "common.names.fullname" .) .Values.serviceAccount.name }}
{{- else -}}
    {{ default "default" .Values.serviceAccount.name }}
{{- end -}}
{{- end -}}

{{/*
ServiceAccount of the controller
*/}}
{{- define "ats-tproxy.controller.serviceAccountName" -}}
{{- if .Values.controller.serviceAccount.create -}}
    {{ default (printf "%s-controller" (include "common.names.fullname" .)) .Values.controller.serviceAccount.name }}
{{- else -}}
    {{ default "default" .Values.controller.serviceAccount.name }}
{{- end -}}
{{- end -}}

{{/*
Return true if there are isolated networks to look after
*/}}
{{- define "ats-tproxy.networks.enabled" -}}
{{- if or .Values.networkEntry.networks .Values.networkEntry.existingConfigmap -}}true{{- end -}}
{{- end -}}

{{/*
ConfigMap with the isolated networks
*/}}
{{- define "ats-tproxy.networks.configMapName" -}}
{{- tpl .Values.networkEntry.existingConfigmap . | default (printf "%s-networks" (include "common.names.fullname" .)) -}}
{{- end -}}

{{/*
Return true if the CAs belong to this release
*/}}
{{- define "ats-tproxy.ownCA" -}}
{{- if not (or .Values.tls.existingSecret .Values.tls.certManager.issuerRef.name) -}}true{{- end -}}
{{- end -}}

{{/*
Names of the CAs, separated by commas
*/}}
{{- define "ats-tproxy.caNames" -}}
{{- $names := list -}}
{{- range .Values.tls.certManager.cas -}}
{{- $names = append $names .name -}}
{{- end -}}
{{- join "," $names -}}
{{- end -}}

{{/*
ConfigMap with the certificates of all CAs
*/}}
{{- define "ats-tproxy.caBundleName" -}}
{{- printf "%s-ca-bundle" (include "common.names.fullname" .) -}}
{{- end -}}

{{/*
Secret with the server certificate, and name of its Certificate.
Each CA has its own server certificate. A change of signingCA is then an ordinary rolling
update: the old pods keep the old certificate, and the new ones wait until theirs is valid
*/}}
{{- define "ats-tproxy.tlsSecretName" -}}
{{- $ca := .Values.tls.certManager.signingCA -}}
{{- if .Values.tls.existingSecret -}}
    {{- tpl .Values.tls.existingSecret . -}}
{{- else if or (eq $ca "ca") .Values.tls.certManager.issuerRef.name -}}
    {{- printf "%s-tls" (include "common.names.fullname" .) -}}
{{- else -}}
    {{- printf "%s-%s-tls" (include "common.names.fullname" .) $ca -}}
{{- end -}}
{{- end -}}

{{/*
Secret with the certificate of the hosts in "forward", and name of its Certificate. Empty if
there is none. It is not part of the other one: pods of the release before an upgrade would
take its names out again
*/}}
{{- define "ats-tproxy.forwardTlsSecretName" -}}
{{- if and .Values.forward (not .Values.tls.existingSecret) -}}
    {{- printf "%s-forward" (include "ats-tproxy.tlsSecretName" .) -}}
{{- end -}}
{{- end -}}

{{/*
Image, Security Context, command, environment, lifecycle and resources of a container
{{ include "ats-tproxy.container" (dict "container" .Values.haproxy "command" (list "haproxy") "context" $) }}
Optional: "image" if it is not the one of the container, "extraResources" for requests and limits,
"env" and "envFrom" with the YAML of the items that the container always has, "lifecycle" with the
default hooks
*/}}
{{- define "ats-tproxy.container" -}}
{{- $values := .context.Values -}}
{{- $image := .image | default .container.image -}}
image: {{ include "common.images.image" (dict "imageRoot" $image "global" $values.global) }}
imagePullPolicy: {{ $image.pullPolicy | quote }}
{{- if .container.containerSecurityContext.enabled }}
securityContext: {{- include "common.compatibility.renderSecurityContext" (dict "secContext" .container.containerSecurityContext "context" .context) | nindent 2 }}
{{- end }}
{{- if $values.diagnosticMode.enabled }}
command: {{- include "common.tplvalues.render" (dict "value" $values.diagnosticMode.command "context" .context) | nindent 2 }}
args: {{- include "common.tplvalues.render" (dict "value" $values.diagnosticMode.args "context" .context) | nindent 2 }}
{{- else }}
command: {{- include "common.tplvalues.render" (dict "value" (.container.command | default .command) "context" .context) | nindent 2 }}
{{- if .container.args }}
args: {{- include "common.tplvalues.render" (dict "value" .container.args "context" .context) | nindent 2 }}
{{- end }}
{{- end }}
{{- if or .env .container.extraEnvVars }}
env:
  {{- with .env }}
  {{- . | nindent 2 }}
  {{- end }}
  {{- if .container.extraEnvVars }}
  {{- include "common.tplvalues.render" (dict "value" .container.extraEnvVars "context" .context) | nindent 2 }}
  {{- end }}
{{- end }}
{{- if or .envFrom .container.extraEnvVarsCM .container.extraEnvVarsSecret }}
envFrom:
  {{- with .envFrom }}
  {{- . | nindent 2 }}
  {{- end }}
  {{- if .container.extraEnvVarsCM }}
  - configMapRef:
      name: {{ include "common.tplvalues.render" (dict "value" .container.extraEnvVarsCM "context" .context) }}
  {{- end }}
  {{- if .container.extraEnvVarsSecret }}
  - secretRef:
      name: {{ include "common.tplvalues.render" (dict "value" .container.extraEnvVarsSecret "context" .context) }}
  {{- end }}
{{- end }}
{{- if not $values.diagnosticMode.enabled }}
{{- with (.container.lifecycleHooks | default .lifecycle) }}
lifecycle: {{- include "common.tplvalues.render" (dict "value" . "context" $.context) | nindent 2 }}
{{- end }}
{{- end }}
{{- $resources := deepCopy (.container.resources | default dict) }}
{{- if and (not $resources) (ne .container.resourcesPreset "none") }}
{{- $resources = include "common.resources.preset" (dict "type" .container.resourcesPreset) | fromYaml }}
{{- end }}
{{- if .extraResources }}
{{- $resources = merge $resources (dict "requests" (deepCopy .extraResources) "limits" (deepCopy .extraResources)) }}
{{- end }}
{{- if $resources }}
resources: {{- toYaml $resources | nindent 2 }}
{{- end }}
{{- end -}}

{{/*
Probes of a container. The handler is the same for all of them
{{ include "ats-tproxy.probes" (dict "container" .Values.haproxy "handler" $handler "context" $) }}
*/}}
{{- define "ats-tproxy.probes" -}}
{{- if not .context.Values.diagnosticMode.enabled -}}
{{- range $probe := list "startupProbe" "livenessProbe" "readinessProbe" }}
{{- $custom := get $.container (printf "custom%s" (title $probe)) }}
{{- $settings := get $.container $probe }}
{{- if $custom }}
{{ $probe }}: {{- include "common.tplvalues.render" (dict "value" $custom "context" $.context) | nindent 2 }}
{{- else if $settings }}
{{- if $settings.enabled }}
{{ $probe }}: {{- toYaml (merge (omit $settings "enabled") $.handler) | nindent 2 }}
{{- end }}
{{- end }}
{{- end }}
{{- end -}}
{{- end -}}

{{/*
API token for one container, instead of every container of the pod
*/}}
{{- define "ats-tproxy.apiAccess" -}}
- name: api-access
  projected:
    sources:
      - serviceAccountToken:
          path: token
          expirationSeconds: 3607
      - configMap:
          name: kube-root-ca.crt
          items:
            - key: ca.crt
              path: ca.crt
{{- end -}}

{{/*
Compile all warnings into a single message, and call fail.
*/}}
{{- define "ats-tproxy.validateValues" -}}
{{- $messages := list -}}
{{- $messages := append $messages (include "ats-tproxy.validateValues.renamed" .) -}}
{{- $messages := append $messages (include "ats-tproxy.validateValues.fullname" .) -}}
{{- $messages := append $messages (include "ats-tproxy.validateValues.entries" .) -}}
{{- $messages := append $messages (include "ats-tproxy.validateValues.ats" .) -}}
{{- $messages := append $messages (include "ats-tproxy.validateValues.pdb" .) -}}
{{- $messages := append $messages (include "ats-tproxy.validateValues.upstreamServers" .) -}}
{{- $messages := append $messages (include "ats-tproxy.validateValues.cas" .) -}}
{{- $messages := append $messages (include "ats-tproxy.validateValues.networks" .) -}}
{{- $messages := append $messages (include "ats-tproxy.validateValues.passthrough" .) -}}
{{- $messages := without $messages "" -}}
{{- $message := join "\n" $messages -}}

{{- if $message -}}
{{-   printf "\nVALUES VALIDATION:\n%s" $message | fail -}}
{{- end -}}
{{- end -}}

{{/* Return true if the value is a port number: {{ include "ats-tproxy.isPort" 443 }} */}}
{{- define "ats-tproxy.isPort" -}}
{{- if regexMatch "^[1-9][0-9]{0,4}$" (toString .) -}}
{{- if le (int .) 65535 -}}true{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of ats-tproxy - Names from before 1.0.0. Ignoring them would stop entries, or open what was closed */}}
{{- define "ats-tproxy.validateValues.renamed" -}}
{{- $errors := list -}}
{{- if hasKey .Values "networks" -}}
{{- $errors = append $errors "networks is now networkEntry.networks" -}}
{{- end -}}
{{- if hasKey .Values.networkEntry "existingConfigMap" -}}
{{- $errors = append $errors "networkEntry.existingConfigMap is now networkEntry.existingConfigmap" -}}
{{- end -}}
{{- if hasKey .Values.networkEntry "openstackSecret" -}}
{{- $errors = append $errors "networkEntry.openstackSecret is now networkEntry.existingSecret" -}}
{{- end -}}
{{- if hasKey .Values.cluster "networkPolicy" -}}
{{- $errors = append $errors "cluster.networkPolicy is now networkPolicy" -}}
{{- end -}}
{{- if $errors -}}
ats-tproxy: renamed parameters
{{- range $errors }}
    {{ . }}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of ats-tproxy - At least one kind of entry */}}
{{- define "ats-tproxy.validateValues.entries" -}}
{{- if not (or .Values.cluster.enabled (include "ats-tproxy.networks.enabled" .)) -}}
ats-tproxy: cluster.enabled, networkEntry.networks
    There is no entry. Please enable the one for Kubernetes, or add an isolated network
{{- end -}}
{{- end -}}

{{/* Validate values of ats-tproxy - The pods of Traffic Server */}}
{{- define "ats-tproxy.validateValues.ats" -}}
{{- if or (lt (int .Values.ats.replicas) 1) (not (include "ats-tproxy.isPort" .Values.ats.port)) -}}
ats-tproxy: ats.replicas, ats.port
    ats.replicas must be 1 or more, and ats.port a port number
{{- end -}}
{{- end -}}

{{/* Validate values of ats-tproxy - Kubernetes only accepts one of the two */}}
{{- define "ats-tproxy.validateValues.pdb" -}}
{{- if and .Values.cluster.pdb.create .Values.cluster.pdb.minAvailable .Values.cluster.pdb.maxUnavailable -}}
ats-tproxy: cluster.pdb
    Please set only one of minAvailable and maxUnavailable
{{- end -}}
{{- end -}}

{{/* Validate values of ats-tproxy - The longest names are the ones of the pods in isolated networks */}}
{{- define "ats-tproxy.validateValues.fullname" -}}
{{- if gt (len (include "common.names.fullname" .)) 32 -}}
ats-tproxy: fullnameOverride
    The name {{ include "common.names.fullname" . }} is too long, the limit is 32 characters.
    Please use a shorter release name, or set fullnameOverride
{{- end -}}
{{- end -}}

{{/* Validate values of ats-tproxy - Without a resolver every other name would be refused */}}
{{- define "ats-tproxy.validateValues.upstreamServers" -}}
{{- if not .Values.dnsmasq.upstreamServers -}}
ats-tproxy: dnsmasq.upstreamServers
    At least one resolver is needed for the names that are not taken over
{{- end -}}
{{- end -}}

{{/* Validate values of ats-tproxy - Names and domains of the CAs */}}
{{- define "ats-tproxy.validateValues.cas" -}}
{{- if include "ats-tproxy.ownCA" . -}}
{{- $errors := list -}}
{{- $names := list -}}
{{- range .Values.tls.certManager.cas -}}
{{- $name := .name | toString -}}
{{- if or (not (regexMatch "^[a-z0-9]([a-z0-9-]{0,18}[a-z0-9])?$" $name)) (has $name (list "tls" "tls-forward" "selfsigned" "controller")) (hasSuffix "-tls" $name) -}}
{{- $errors = append $errors (printf "%q cannot be the name of a CA" $name) -}}
{{- end -}}
{{- if has $name $names -}}
{{- $errors = append $errors (printf "%q is there twice" $name) -}}
{{- end -}}
{{- $names = append $names $name -}}
{{- range .permittedDomains -}}
{{- if not (regexMatch "^[a-z0-9-]+([.][a-z0-9-]+)+$" .) -}}
{{- $errors = append $errors (printf "%q is not a plain domain. Subdomains are included, so write no dot or * in front" .) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if not (has .Values.tls.certManager.signingCA $names) -}}
{{- $errors = append $errors (printf "signingCA: there is no CA %q" .Values.tls.certManager.signingCA) -}}
{{- end -}}
{{- if $errors -}}
ats-tproxy: tls.certManager.cas
{{- range $errors }}
    {{ . }}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of ats-tproxy - Hosts that go to another Service instead of Traffic Server */}}
{{- define "ats-tproxy.validateValues.passthrough" -}}
{{- $errors := list -}}
{{- $hosts := list -}}
{{- $label := "^[a-z0-9]([a-z0-9-]*[a-z0-9])?$" -}}
{{- $permitted := list -}}
{{- if include "ats-tproxy.ownCA" . -}}
{{- range .Values.tls.certManager.cas -}}
{{- if eq .name $.Values.tls.certManager.signingCA -}}
{{- $permitted = .permittedDomains | default list -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- range $key := list "passthrough" "forward" -}}
{{- range (get $.Values $key) -}}
{{- $host := .host | default "" | toString -}}
{{- if or (not (regexMatch "^[a-z0-9-]+([.][a-z0-9-]+)+$" $host)) (regexMatch "^[0-9.]+$" $host) -}}
{{- $errors = append $errors (printf "%s: host %q is not a plain host name in lower case" $key $host) -}}
{{- end -}}
{{- if has $host $hosts -}}
{{- $errors = append $errors (printf "%s: %q is there twice, in this list or in both" $key $host) -}}
{{- end -}}
{{- $hosts = append $hosts $host -}}
{{- if not (regexMatch $label (.service | default "" | toString)) -}}
{{- $errors = append $errors (printf "%s: %s: service must be the name of a Service, without its namespace" $key $host) -}}
{{- end -}}
{{- if and .namespace (not (regexMatch $label (toString .namespace))) -}}
{{- $errors = append $errors (printf "%s: %s: %q is not a namespace" $key $host (toString .namespace)) -}}
{{- end -}}
{{- $item := . -}}
{{- range $port := ternary (list "httpPort" "httpsPort") (list "port") (eq $key "passthrough") -}}
{{- if hasKey $item $port -}}
{{- if not (include "ats-tproxy.isPort" (get $item $port)) -}}
{{- $errors = append $errors (printf "%s: %s: %s must be a port number" $key $host $port) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if and (eq $key "forward") $permitted -}}
{{- $inside := false -}}
{{- range $permitted -}}
{{- if hasSuffix (printf ".%s" .) (printf ".%s" $host) -}}
{{- $inside = true -}}
{{- end -}}
{{- end -}}
{{- if not $inside -}}
{{- $errors = append $errors (printf "forward: the CA %q is not allowed to sign %s, see permittedDomains" $.Values.tls.certManager.signingCA $host) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if $errors -}}
ats-tproxy: passthrough, forward
{{- range $errors }}
    {{ . }}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of ats-tproxy - Isolated networks and the credentials for them */}}
{{- define "ats-tproxy.validateValues.networks" -}}
{{- $errors := list -}}
{{- $names := list -}}
{{- if and (include "ats-tproxy.networks.enabled" .) (not .Values.networkEntry.existingSecret) -}}
{{- $errors = append $errors "existingSecret: isolated networks need a Secret with the OS_* variables of an OpenStack account" -}}
{{- end -}}
{{- if and .Values.networkEntry.networks .Values.networkEntry.existingConfigmap -}}
{{- $errors = append $errors "Please set only one of networks and existingConfigmap" -}}
{{- end -}}
{{- range .Values.networkEntry.networks -}}
{{- $name := .name | default "" | toString -}}
{{- if not (regexMatch "^[a-z0-9]([a-z0-9-]{0,18}[a-z0-9])?$" $name) -}}
{{- $errors = append $errors (printf "networks: the name %q must be at most 20 lower case letters, digits and dashes" $name) -}}
{{- end -}}
{{- if has $name $names -}}
{{- $errors = append $errors (printf "networks: %q is there twice" $name) -}}
{{- end -}}
{{- $names = append $names $name -}}
{{- if not .network -}}
{{- $errors = append $errors (printf "networks: %s: network must be the ID of the Neutron network" $name) -}}
{{- end -}}
{{- range $field := keys (omit . "name" "network" "atsVipV4" "atsVipV6" "dnsVipV4" "dnsVipV6" "mtu" "delete") | sortAlpha -}}
{{- $errors = append $errors (printf "networks: %s: unknown field %q" $name $field) -}}
{{- end -}}
{{- end -}}
{{- if $errors -}}
ats-tproxy: networkEntry
{{- range $errors }}
    {{ . }}
{{- end -}}
{{- end -}}
{{- end -}}
