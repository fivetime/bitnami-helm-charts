{{/*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/* vim: set filetype=mustache: */}}

{{/*
Namespace of Traffic Server
*/}}
{{- define "atstproxy.ats.namespace" -}}
{{- tpl .Values.ats.namespace . | default (include "common.names.namespace" .) -}}
{{- end -}}

{{/*
ConfigMap with the rules of Traffic Server
*/}}
{{- define "atstproxy.ats.remapConfigMapName" -}}
{{- tpl .Values.ats.remapConfigMap . | default (printf "%s-remap" .Values.ats.name) -}}
{{- end -}}

{{/*
ServiceAccount of the entries
*/}}
{{- define "atstproxy.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
    {{ default (include "common.names.fullname" .) .Values.serviceAccount.name }}
{{- else -}}
    {{ default "default" .Values.serviceAccount.name }}
{{- end -}}
{{- end -}}

{{/*
ServiceAccount of the controller
*/}}
{{- define "atstproxy.controller.serviceAccountName" -}}
{{- if .Values.controller.serviceAccount.create -}}
    {{ default (printf "%s-controller" (include "common.names.fullname" .)) .Values.controller.serviceAccount.name }}
{{- else -}}
    {{ default "default" .Values.controller.serviceAccount.name }}
{{- end -}}
{{- end -}}

{{/*
Return true if there are isolated networks to look after
*/}}
{{- define "atstproxy.networks.enabled" -}}
{{- if or .Values.networks .Values.networkEntry.existingConfigMap -}}true{{- end -}}
{{- end -}}

{{/*
ConfigMap with the isolated networks
*/}}
{{- define "atstproxy.networks.configMapName" -}}
{{- tpl .Values.networkEntry.existingConfigMap . | default (printf "%s-networks" (include "common.names.fullname" .)) -}}
{{- end -}}

{{/*
Return true if the CAs belong to this release
*/}}
{{- define "atstproxy.ownCA" -}}
{{- if not (or .Values.tls.existingSecret .Values.tls.certManager.issuerRef.name) -}}true{{- end -}}
{{- end -}}

{{/*
Names of the CAs, separated by commas
*/}}
{{- define "atstproxy.caNames" -}}
{{- $names := list -}}
{{- range .Values.tls.certManager.cas -}}
{{- $names = append $names .name -}}
{{- end -}}
{{- join "," $names -}}
{{- end -}}

{{/*
ConfigMap with the certificates of all CAs
*/}}
{{- define "atstproxy.caBundleName" -}}
{{- printf "%s-ca-bundle" (include "common.names.fullname" .) -}}
{{- end -}}

{{/*
Secret with the server certificate, and name of its Certificate.
Each CA has its own server certificate. A change of signingCA is then an ordinary rolling
update: the old pods keep the old certificate, and the new ones wait until theirs is valid
*/}}
{{- define "atstproxy.tlsSecretName" -}}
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
{{- define "atstproxy.forwardTlsSecretName" -}}
{{- if and .Values.forward (not .Values.tls.existingSecret) -}}
    {{- printf "%s-forward" (include "atstproxy.tlsSecretName" .) -}}
{{- end -}}
{{- end -}}

{{/*
Image, Security Context and resources of a container
{{ include "atstproxy.container" (dict "container" .Values.haproxy "context" $) }}
Optional: "image" if it is not the one of the container, "extraResources" for requests and limits
*/}}
{{- define "atstproxy.container" -}}
{{- $image := .image | default .container.image -}}
image: {{ include "common.images.image" (dict "imageRoot" $image "global" .context.Values.global) }}
imagePullPolicy: {{ $image.pullPolicy | quote }}
{{- if .container.containerSecurityContext.enabled }}
securityContext: {{- include "common.compatibility.renderSecurityContext" (dict "secContext" .container.containerSecurityContext "context" .context) | nindent 2 }}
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
{{ include "atstproxy.probes" (dict "container" .Values.haproxy "handler" $handler "context" $) }}
*/}}
{{- define "atstproxy.probes" -}}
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
Command of every container in diagnostic mode
*/}}
{{- define "atstproxy.diagnosticCommand" -}}
command: {{- include "common.tplvalues.render" (dict "value" .Values.diagnosticMode.command "context" $) | nindent 2 }}
args: {{- include "common.tplvalues.render" (dict "value" .Values.diagnosticMode.args "context" $) | nindent 2 }}
{{- end -}}

{{/*
API token for one container, instead of every container of the pod
*/}}
{{- define "atstproxy.apiAccess" -}}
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
{{- define "atstproxy.validateValues" -}}
{{- $messages := list -}}
{{- $messages := append $messages (include "atstproxy.validateValues.fullname" .) -}}
{{- $messages := append $messages (include "atstproxy.validateValues.upstreamServers" .) -}}
{{- $messages := append $messages (include "atstproxy.validateValues.cas" .) -}}
{{- $messages := append $messages (include "atstproxy.validateValues.networks" .) -}}
{{- $messages := append $messages (include "atstproxy.validateValues.passthrough" .) -}}
{{- $messages := without $messages "" -}}
{{- $message := join "\n" $messages -}}

{{- if $message -}}
{{-   printf "\nVALUES VALIDATION:\n%s" $message | fail -}}
{{- end -}}
{{- end -}}

{{/* Validate values of ats-tproxy - The longest names are the ones of the pods in isolated networks */}}
{{- define "atstproxy.validateValues.fullname" -}}
{{- if gt (len (include "common.names.fullname" .)) 32 -}}
ats-tproxy: fullnameOverride
    The name {{ include "common.names.fullname" . }} is too long, the limit is 32 characters.
    Please use a shorter release name, or set fullnameOverride
{{- end -}}
{{- end -}}

{{/* Validate values of ats-tproxy - Without a resolver every other name would be refused */}}
{{- define "atstproxy.validateValues.upstreamServers" -}}
{{- if not .Values.dnsmasq.upstreamServers -}}
ats-tproxy: dnsmasq.upstreamServers
    At least one resolver is needed for the names that are not taken over
{{- end -}}
{{- end -}}

{{/* Validate values of ats-tproxy - Names and domains of the CAs */}}
{{- define "atstproxy.validateValues.cas" -}}
{{- if include "atstproxy.ownCA" . -}}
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
{{- define "atstproxy.validateValues.passthrough" -}}
{{- $errors := list -}}
{{- $hosts := list -}}
{{- $label := "^[a-z0-9]([a-z0-9-]*[a-z0-9])?$" -}}
{{- $permitted := list -}}
{{- if include "atstproxy.ownCA" . -}}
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

{{/* Validate values of ats-tproxy - Credentials for the isolated networks */}}
{{- define "atstproxy.validateValues.networks" -}}
{{- if and (include "atstproxy.networks.enabled" .) (not .Values.networkEntry.openstackSecret) -}}
ats-tproxy: networkEntry.openstackSecret
    Isolated networks need a Secret with the OS_* variables of an OpenStack account
{{- end -}}
{{- end -}}
