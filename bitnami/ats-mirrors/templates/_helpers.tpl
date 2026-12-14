{{/*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/* vim: set filetype=mustache: */}}

{{/*
Namespace of Traffic Server
*/}}
{{- define "atsmirrors.ats.namespace" -}}
{{- tpl .Values.ats.namespace . | default (include "common.names.namespace" .) -}}
{{- end -}}

{{/*
Secret with the certificate, and name of its Certificate
*/}}
{{- define "atsmirrors.tlsSecretName" -}}
{{- tpl .Values.tls.existingSecret . | default (printf "%s-tls" (include "common.names.fullname" .)) -}}
{{- end -}}

{{/*
Repositories that are not disabled, with their host name in the rules of Traffic Server
*/}}
{{- define "atsmirrors.repositories" -}}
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
{{- define "atsmirrors.regex" -}}
{{- regexQuoteMeta . | replace "\\" "\\\\" | replace "\"" "\\\"" -}}
{{- end -}}

{{/*
What NGINX does for a repository
{{ include "atsmirrors.location" (dict "name" $name "repository" $repository) }}
*/}}
{{- define "atsmirrors.location" -}}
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
proxy_redirect "~*^https?://{{ include "atsmirrors.regex" (regexReplaceAll "^https?://" $address "") }}(.*)$" /{{ $name }}/$1;
{{- end }}
proxy_redirect "~*^https?://{{ include "atsmirrors.regex" $repository.host }}/(.*)$" /{{ $name }}/$1;
proxy_redirect "~^{{ include "atsmirrors.regex" (regexReplaceAll "^https?://[^/]+" $repository.origin "") }}(?!/)(.*)$" /{{ $name }}/$1;
proxy_pass http://ats$path;
{{- end -}}

{{/*
Probe of the container
{{ include "atsmirrors.probe" (dict "probe" "livenessProbe" "context" $) }}
*/}}
{{- define "atsmirrors.probe" -}}
{{- $nginx := .context.Values.nginx -}}
{{- $custom := get $nginx (printf "custom%s" (title .probe)) -}}
{{- $settings := get $nginx .probe -}}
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
{{- define "atsmirrors.validateValues" -}}
{{- $messages := list -}}
{{- $messages := append $messages (include "atsmirrors.validateValues.repositories" .) -}}
{{- $messages := append $messages (include "atsmirrors.validateValues.hostnames" .) -}}
{{- $messages := append $messages (include "atsmirrors.validateValues.limits" .) -}}
{{- $messages := append $messages (include "atsmirrors.validateValues.grace" .) -}}
{{- $messages := append $messages (include "atsmirrors.validateValues.tls" .) -}}
{{- $messages := without $messages "" -}}
{{- $message := join "\n" $messages -}}

{{- if $message -}}
{{-   printf "\nVALUES VALIDATION:\n%s" $message | fail -}}
{{- end -}}
{{- end -}}

{{/* Validate values of ats-mirrors - Names, origins and hosts of the repositories */}}
{{- define "atsmirrors.validateValues.repositories" -}}
{{- $errors := list -}}
{{- $repositories := include "atsmirrors.repositories" . | fromYaml -}}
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
{{- define "atsmirrors.validateValues.hostnames" -}}
{{- range .Values.hostnames -}}
{{- if not (regexMatch "^[a-z0-9-]+([.][a-z0-9-]+)*$" (toString .)) }}
ats-mirrors: hostnames
    {{ printf "%q" (toString .) }} is not a plain host name
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of ats-mirrors - Values that go into nginx.conf */}}
{{- define "atsmirrors.validateValues.limits" -}}
{{- if not (regexMatch "^[0-9]+[kKmM]?$" (toString .Values.limits.ratePerConnection)) -}}
ats-mirrors: limits.ratePerConnection
    {{ printf "%q" (toString .Values.limits.ratePerConnection) }} is not a size like 10m. Write large numbers as a string
{{- end -}}
{{- end -}}

{{/* Validate values of ats-mirrors - Without time the running downloads are cut off at once */}}
{{- define "atsmirrors.validateValues.grace" -}}
{{- if lt (int .Values.terminationGracePeriodSeconds) (add (int .Values.preStopSleepSeconds) 60) -}}
ats-mirrors: terminationGracePeriodSeconds
    It must be at least 60 seconds more than preStopSleepSeconds
{{- end -}}
{{- end -}}

{{/* Validate values of ats-mirrors - Source of the certificate */}}
{{- define "atsmirrors.validateValues.tls" -}}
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
