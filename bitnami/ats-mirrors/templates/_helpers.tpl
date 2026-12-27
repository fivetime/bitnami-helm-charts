{{/*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/* vim: set filetype=mustache: */}}

{{/*
Namespace of Traffic Server
*/}}
{{- define "ats-mirrors.ats.namespace" -}}
{{- tpl .Values.ats.namespace . | default (include "common.names.namespace" .) -}}
{{- end -}}

{{/*
Name of the ServiceAccount
*/}}
{{- define "ats-mirrors.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
    {{ default (include "common.names.fullname" .) .Values.serviceAccount.name }}
{{- else -}}
    {{ default "default" .Values.serviceAccount.name }}
{{- end -}}
{{- end -}}

{{/*
Secret with the certificate, and name of its Certificate
*/}}
{{- define "ats-mirrors.tlsSecretName" -}}
{{- tpl .Values.tls.existingSecret . | default (printf "%s-tls" (include "common.names.fullname" .)) -}}
{{- end -}}

{{/*
Repositories that are not disabled, with their host name in the rules of Traffic Server
*/}}
{{- define "ats-mirrors.repositories" -}}
{{- $repositories := dict -}}
{{- range $name, $repository := .Values.repositories -}}
{{- if $repository -}}
{{- if ne (toString $repository.enabled) "false" -}}
{{- $_ := set $repositories $name (dict "origin" $repository.origin "host" ($repository.host | default (printf "%s%s" $name $.Values.ats.hostSuffix)) "redirects" ($repository.redirects | default list) "probe" ($repository.probe | default "" | toString)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- toYaml $repositories -}}
{{- end -}}

{{/*
Text as a literal in an NGINX regular expression between double quotes
*/}}
{{- define "ats-mirrors.regex" -}}
{{- regexQuoteMeta . | replace "\\" "\\\\" | replace "\"" "\\\"" -}}
{{- end -}}

{{/*
What NGINX does for a repository
{{ include "ats-mirrors.location" (dict "name" $name "repository" $repository) }}
*/}}
{{- define "ats-mirrors.location" -}}
{{- $name := .name -}}
{{- $repository := .repository -}}
# The host comes from here, the client has no say in it
set $ats_host {{ $repository.host }};
# The name has to be written plainly. NGINX finds the location by the decoded path, but
# passes the original one on: with /name%2Fx/ it would not check what it passes on
if ($repository != {{ $name }}) {
  return 404;
}
# Redirects of the origin come back here. Any other one is passed on as it is
{{- range $address := prepend $repository.redirects $repository.origin }}
proxy_redirect "~*^https?://{{ include "ats-mirrors.regex" (regexReplaceAll "^https?://" $address "") }}(.*)$" /{{ $name }}/$1;
{{- end }}
proxy_redirect "~*^https?://{{ include "ats-mirrors.regex" $repository.host }}/(.*)$" /{{ $name }}/$1;
proxy_redirect "~^{{ include "ats-mirrors.regex" (regexReplaceAll "^https?://[^/]+" $repository.origin "") }}(?!/)(.*)$" /{{ $name }}/$1;
proxy_pass http://ats$path;
{{- end -}}

{{/*
Probe of the container
{{ include "ats-mirrors.probe" (dict "probe" "livenessProbe" "context" $) }}
*/}}
{{- define "ats-mirrors.probe" -}}
{{- $custom := get .context.Values (printf "custom%s" (title .probe)) -}}
{{- $settings := get .context.Values .probe -}}
{{- if .context.Values.diagnosticMode.enabled -}}
{{- else if $custom -}}
{{ .probe }}: {{- include "common.tplvalues.render" (dict "value" $custom "context" .context) | nindent 2 }}
{{- else if $settings.enabled -}}
{{ .probe }}: {{- toYaml (merge (omit $settings "enabled") (dict "httpGet" (dict "path" "/healthz" "port" "health"))) | nindent 2 }}
{{- end -}}
{{- end -}}

{{/*
Compile all warnings into a single message, and call fail.
*/}}
{{- define "ats-mirrors.validateValues" -}}
{{- $messages := list -}}
{{- $messages := append $messages (include "ats-mirrors.validateValues.renamed" .) -}}
{{- $messages := append $messages (include "ats-mirrors.validateValues.ats" .) -}}
{{- $messages := append $messages (include "ats-mirrors.validateValues.ports" .) -}}
{{- $messages := append $messages (include "ats-mirrors.validateValues.networks" .) -}}
{{- $messages := append $messages (include "ats-mirrors.validateValues.pdb" .) -}}
{{- $messages := append $messages (include "ats-mirrors.validateValues.repositories" .) -}}
{{- $messages := append $messages (include "ats-mirrors.validateValues.hostnames" .) -}}
{{- $messages := append $messages (include "ats-mirrors.validateValues.limits" .) -}}
{{- $messages := append $messages (include "ats-mirrors.validateValues.grace" .) -}}
{{- $messages := append $messages (include "ats-mirrors.validateValues.tls" .) -}}
{{- $messages := without $messages "" -}}
{{- $message := join "\n" $messages -}}

{{- if $message -}}
{{-   printf "\nVALUES VALIDATION:\n%s" $message | fail -}}
{{- end -}}
{{- end -}}

{{/* Validate values of ats-mirrors - Names, origins and hosts of the repositories */}}
{{- define "ats-mirrors.validateValues.repositories" -}}
{{- $errors := list -}}
{{- $repositories := include "ats-mirrors.repositories" . | fromYaml -}}
{{- range $name, $repository := $repositories -}}
{{- if not (regexMatch "^[a-z0-9]([a-z0-9._-]*[a-z0-9])?$" $name) -}}
{{- $errors = append $errors (printf "%q cannot be the path of a repository: lower case letters, digits, dots, dashes and underscores" $name) -}}
{{- end -}}
{{- range prepend $repository.redirects ($repository.origin | default "") -}}
{{- if not (regexMatch "^https?://[A-Za-z0-9.-]+(:[0-9]+)?/([A-Za-z0-9._~/+-]*/)?$" (toString .)) -}}
{{- $errors = append $errors (printf "%s: %q is not an address like https://host/path/ with a final slash" $name (toString .)) -}}
{{- end -}}
{{- end -}}
{{- if not (regexMatch "^([A-Za-z0-9._~+-]+(/[A-Za-z0-9._~+-]+)*)?$" $repository.probe) -}}
{{- $errors = append $errors (printf "%s: %q is not a path for the probe, without a slash in front" $name $repository.probe) -}}
{{- end -}}
{{- if not (regexMatch "^[a-z0-9.-]+$" (toString $repository.host)) -}}
{{- $errors = append $errors (printf "%s: %q is not a host name" $name (toString $repository.host)) -}}
{{- end -}}
{{- end -}}
{{- /* The first rule of a host name counts, so the second repository would get the files of the first one */ -}}
{{- $origins := dict -}}
{{- range $name, $repository := $repositories -}}
{{- $origin := get $origins $repository.host -}}
{{- if and $origin (ne $origin (toString $repository.origin)) -}}
{{- $errors = append $errors (printf "%s: the host %q belongs to a repository with another origin already" $name $repository.host) -}}
{{- end -}}
{{- $_ := set $origins $repository.host (toString $repository.origin) -}}
{{- end -}}
{{- if not $repositories -}}
{{- $errors = append $errors "There is no repository" -}}
{{- end -}}
{{- if $errors -}}
ats-mirrors: repositories
{{- range $errors }}
    {{ . }}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of ats-mirrors - Names of the mirror */}}
{{- define "ats-mirrors.validateValues.hostnames" -}}
{{- range .Values.hostnames -}}
{{- if not (regexMatch "^[a-z0-9-]+([.][a-z0-9-]+)*$" (toString .)) }}
ats-mirrors: hostnames
    {{ printf "%q" (toString .) }} is not a plain host name
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of ats-mirrors - Parameters of 0.1 */}}
{{- define "ats-mirrors.validateValues.renamed" -}}
{{- if hasKey .Values "nginx" -}}
ats-mirrors: nginx
    The parameters below "nginx" are at the top level now, e.g. nginx.image is image
{{- end -}}
{{- end -}}

{{/*
"true" for a port
{{ include "ats-mirrors.isPort" 8080 }}
*/}}
{{- define "ats-mirrors.isPort" -}}
{{- if regexMatch "^[1-9][0-9]{0,4}$" (toString .) -}}
{{- if le (int .) 65535 -}}true{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of ats-mirrors - Traffic Server */}}
{{- define "ats-mirrors.validateValues.ats" -}}
{{- $errors := list -}}
{{- if lt (int .Values.ats.replicas) 1 -}}
{{- $errors = append $errors "ats.replicas must be 1 or more, the same as replicaCount of Traffic Server" -}}
{{- end -}}
{{- $label := "^[a-z0-9]([a-z0-9-]*[a-z0-9])?$" -}}
{{- if not (regexMatch $label (toString .Values.ats.name)) -}}
{{- $errors = append $errors (printf "ats.name: %q is not the name of a StatefulSet" (toString .Values.ats.name)) -}}
{{- end -}}
{{- if and .Values.ats.headlessService (not (regexMatch $label (toString .Values.ats.headlessService))) -}}
{{- $errors = append $errors (printf "ats.headlessService: %q is not the name of a Service" (toString .Values.ats.headlessService)) -}}
{{- end -}}
{{- if not (include "ats-mirrors.isPort" .Values.ats.port) -}}
{{- $errors = append $errors (printf "ats.port: %q is not a port" (toString .Values.ats.port)) -}}
{{- end -}}
{{- range .Values.ats.denyPaths -}}
{{- if not (hasPrefix "/" (toString .)) -}}
{{- $errors = append $errors (printf "ats.denyPaths: %q does not begin with a slash" (toString .)) -}}
{{- end -}}
{{- end -}}
{{- if $errors -}}
ats-mirrors: ats
{{- range $errors }}
    {{ . }}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of ats-mirrors - Ports of the container */}}
{{- define "ats-mirrors.validateValues.ports" -}}
{{- $errors := list -}}
{{- $seen := dict -}}
{{- range $name := list "http" "https" "health" -}}
{{- $port := toString (get $.Values.containerPorts $name) -}}
{{- if not (include "ats-mirrors.isPort" $port) -}}
{{- $errors = append $errors (printf "%s: %q is not a port" $name $port) -}}
{{- end -}}
{{- if hasKey $seen $port -}}
{{- $errors = append $errors (printf "%s and %s are both %s" (get $seen $port) $name $port) -}}
{{- end -}}
{{- $_ := set $seen $port $name -}}
{{- end -}}
{{- if $errors -}}
ats-mirrors: containerPorts
{{- range $errors }}
    {{ . }}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of ats-mirrors - Networks and the header that go into nginx.conf */}}
{{- define "ats-mirrors.validateValues.networks" -}}
{{- $errors := list -}}
{{- range $name, $networks := dict "limits.trustedNetworks" .Values.limits.trustedNetworks "realIP.trustedProxies" .Values.realIP.trustedProxies -}}
{{- range $networks -}}
{{- if not (regexMatch "^([0-9]{1,3}([.][0-9]{1,3}){3}(/[0-9]{1,2})?|[0-9a-fA-F]*:[0-9a-fA-F:.]*(/[0-9]{1,3})?)$" (toString .)) -}}
{{- $errors = append $errors (printf "%s: %q is not a network like 10.0.0.0/8 or fc00::/7" $name (toString .)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if not (regexMatch "^[A-Za-z0-9-]+$" (toString .Values.realIP.header)) -}}
{{- $errors = append $errors (printf "realIP.header: %q is not the name of a header" (toString .Values.realIP.header)) -}}
{{- end -}}
{{- if $errors -}}
ats-mirrors: networks
{{- range $errors }}
    {{ . }}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of ats-mirrors - Kubernetes accepts only one of them */}}
{{- define "ats-mirrors.validateValues.pdb" -}}
{{- if and .Values.pdb.create .Values.pdb.minAvailable .Values.pdb.maxUnavailable -}}
ats-mirrors: pdb
    Please set only one of minAvailable and maxUnavailable
{{- end -}}
{{- end -}}

{{/* Validate values of ats-mirrors - Numbers that go into nginx.conf */}}
{{- define "ats-mirrors.validateValues.limits" -}}
{{- $errors := list -}}
{{- if not (regexMatch "^[0-9]+[kKmM]?$" (toString .Values.limits.ratePerConnection)) -}}
{{- $errors = append $errors (printf "limits.ratePerConnection: %q is not a size like 10m. Write large numbers as a string" (toString .Values.limits.ratePerConnection)) -}}
{{- end -}}
{{- range $name := list "connectionsPerClient" "connectionsTotal" -}}
{{- if lt (int (get $.Values.limits $name)) 0 -}}
{{- $errors = append $errors (printf "limits.%s must be 0 or more" $name) -}}
{{- end -}}
{{- end -}}
{{- range $name := list "workerProcesses" "workerConnections" -}}
{{- if lt (int (get $.Values $name)) 1 -}}
{{- $errors = append $errors (printf "%s must be 1 or more" $name) -}}
{{- end -}}
{{- end -}}
{{- if $errors -}}
ats-mirrors: limits
{{- range $errors }}
    {{ . }}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of ats-mirrors - Without time the running downloads are cut off at once */}}
{{- define "ats-mirrors.validateValues.grace" -}}
{{- if lt (int .Values.terminationGracePeriodSeconds) (add (int .Values.preStopSleepSeconds) 60) -}}
ats-mirrors: terminationGracePeriodSeconds
    It must be at least 60 seconds more than preStopSleepSeconds
{{- end -}}
{{- end -}}

{{/* Validate values of ats-mirrors - Source of the certificate */}}
{{- define "ats-mirrors.validateValues.tls" -}}
{{- if and .Values.tls.enabled (not .Values.tls.existingSecret) -}}
{{- if not .Values.tls.certManager.issuerRef.name }}
ats-mirrors: tls
    Set tls.existingSecret, or tls.certManager.issuerRef.name
{{- end -}}
{{- if not .Values.hostnames }}
ats-mirrors: hostnames
    cert-manager needs at least one name for the certificate
{{- end -}}
{{- end -}}
{{- end -}}
