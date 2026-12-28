{{- /*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/*
Return the proper PowerDNS Recursor image name
*/}}
{{- define "powerdns-recursor.image" -}}
{{- include "common.images.image" (dict "imageRoot" .Values.image "global" .Values.global) -}}
{{- end -}}

{{/*
Return the proper Docker Image Registry Secret Names
*/}}
{{- define "powerdns-recursor.imagePullSecrets" -}}
{{- include "common.images.renderPullSecrets" (dict "images" (list .Values.image) "context" $) -}}
{{- end -}}

{{/*
Create the name of the service account to use
*/}}
{{- define "powerdns-recursor.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
    {{ default (include "common.names.fullname" .) .Values.serviceAccount.name }}
{{- else -}}
    {{ default "default" .Values.serviceAccount.name }}
{{- end -}}
{{- end -}}

{{/*
Name of the ConfigMap with the configuration
*/}}
{{- define "powerdns-recursor.configmapName" -}}
{{- if .Values.existingConfigmap -}}
    {{- tpl .Values.existingConfigmap . -}}
{{- else -}}
    {{- include "common.names.fullname" . -}}
{{- end -}}
{{- end -}}

{{/*
Name of the secret with the passwords
*/}}
{{- define "powerdns-recursor.secretName" -}}
{{- if .Values.existingSecret -}}
    {{- tpl .Values.existingSecret . -}}
{{- else -}}
    {{- include "common.names.fullname" . -}}
{{- end -}}
{{- end -}}

{{/*
Settings of the recursor. The init container adds the addresses to listen on and the passwords in include_dir
*/}}
{{- define "powerdns-recursor.configuration" -}}
{{- $recursor := dict "include_dir" "/etc/recursor.d" "socket_dir" "/var/run/pdns-recursor" "threads" .Values.threads "version_string" "anonymous" "security_poll_suffix" "" -}}
{{- $forward := list -}}
{{- $recurse := list -}}
{{- $names := false -}}
{{- /* Zones that do not exist on the internet, or are not signed below a signed domain, would fail the validation */ -}}
{{- $unsigned := .Values.dnssec.negativeTrustAnchors -}}
{{- $anchors := list -}}
{{- range concat .Values.dnssec.trustAnchors .Values.dnssec.negativeTrustAnchors -}}
{{- $anchors = append $anchors (trimSuffix "." .name) -}}
{{- end -}}
{{- range .Values.forwardZones -}}
{{- if .recurse -}}
{{- $recurse = append $recurse (omit . "validate") -}}
{{- else -}}
{{- $forward = append $forward (omit . "recurse" "validate") -}}
{{- end -}}
{{- if not (or .validate (eq .zone ".") (has (trimSuffix "." .zone) $anchors)) -}}
{{- $unsigned = append $unsigned (dict "name" .zone "reason" "forwarded zone") -}}
{{- end -}}
{{- range .forwarders -}}
{{- if include "powerdns-recursor.isName" . -}}
{{- $names = true -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if $forward -}}
{{- $_ := set $recursor "forward_zones" $forward -}}
{{- end -}}
{{- if $recurse -}}
{{- $_ := set $recursor "forward_zones_recurse" $recurse -}}
{{- end -}}
{{- if $names -}}
{{- $_ := set $recursor "system_resolver_ttl" .Values.forwarderResolveInterval -}}
{{- $_ := set $recursor "system_resolver_interval" .Values.forwarderResolveInterval -}}
{{- end -}}
{{- $rpzs := list -}}
{{- range .Values.rpzs -}}
{{- $rpz := omit . "content" -}}
{{- if .content -}}
{{- $rpz = merge (dict "name" (printf "/etc/powerdns/rpz-%s.zone" .name)) (dict "policyName" (default .name .policyName)) $rpz -}}
{{- end -}}
{{- $rpzs = append $rpzs $rpz -}}
{{- end -}}
{{- if $rpzs -}}
{{- $_ := set $recursor "rpzs" $rpzs -}}
{{- end -}}
{{- if .Values.dns64Prefix -}}
{{- $_ := set $recursor "dns64_prefix" .Values.dns64Prefix -}}
{{- end -}}
{{- if .Values.luaScript -}}
{{- $_ := set $recursor "lua_dns_script" "/etc/powerdns/script.lua" -}}
{{- end -}}
{{- $dnssec := dict "validation" .Values.dnssec.validation "log_bogus" .Values.dnssec.logBogus -}}
{{- if .Values.dnssec.trustAnchors -}}
{{- $_ := set $dnssec "trustanchors" .Values.dnssec.trustAnchors -}}
{{- end -}}
{{- if $unsigned -}}
{{- $_ := set $dnssec "negative_trustanchors" $unsigned -}}
{{- end -}}
{{- $webservice := dict "webserver" .Values.webserver.enabled -}}
{{- if .Values.webserver.enabled -}}
{{- $webservice = merge $webservice (dict "address" "0.0.0.0" "port" .Values.containerPorts.http "allow_from" .Values.webserver.allowedNetworks) -}}
{{- end -}}
{{- $cache := dict "max_entries" .Values.cache.maxEntries "max_ttl" .Values.cache.maxTTL "max_negative_ttl" .Values.cache.maxNegativeTTL "serve_stale_extensions" .Values.cache.serveStaleExtensions -}}
{{- $configuration := dict
  "incoming" (dict "port" .Values.containerPorts.dns "allow_from" .Values.acl.allowedNetworks)
  "recursor" $recursor
  "dnssec" $dnssec
  "recordcache" $cache
  "packetcache" (dict "disable" (not .Values.packetCache.enabled) "max_entries" .Values.packetCache.maxEntries)
  "logging" (dict "loglevel" .Values.logging.level "quiet" (not .Values.logging.queries) "disable_syslog" true)
  "webservice" $webservice
-}}
{{- $extra := include "common.tplvalues.render" (dict "value" .Values.extraConfiguration "context" $) | fromYaml -}}
{{- mergeOverwrite $configuration $extra | toYaml -}}
{{- end -}}

{{/*
Return true if a forwarder is a name and not an IP address
{{ include "powerdns-recursor.isName" "powerdns-auth:53" }}
*/}}
{{- define "powerdns-recursor.isName" -}}
{{- if not (regexMatch "^([0-9.]+(:[0-9]+)?|\\[?[0-9A-Fa-f.]*:[0-9A-Fa-f:.]*:[0-9A-Fa-f:.]*(\\]:[0-9]+)?)$" .) -}}
true
{{- end -}}
{{- end -}}

{{/*
Compile all validation errors into a single message
*/}}
{{- define "powerdns-recursor.validateValues" -}}
{{- $messages := list -}}
{{- if not .Values.existingConfigmap -}}
{{- $messages = append $messages (include "powerdns-recursor.validateValues.zones" .) -}}
{{- $messages = append $messages (include "powerdns-recursor.validateValues.dnssec" .) -}}
{{- end -}}
{{- $messages = append $messages (include "powerdns-recursor.validateValues.webserver" .) -}}
{{- $messages = append $messages (include "powerdns-recursor.validateValues.resources" .) -}}
{{- $messages = without $messages "" -}}
{{- if $messages -}}
{{- printf "\nVALUES VALIDATION:\n%s" (join "\n" $messages) | fail -}}
{{- end -}}
{{- end -}}

{{/* Validate values of PowerDNS Recursor - Zones */}}
{{- define "powerdns-recursor.validateValues.zones" -}}
{{- if not .Values.acl.allowedNetworks }}
powerdns-recursor: acl.allowedNetworks
    At least one network is required.
{{- end -}}
{{- range $i, $zone := .Values.forwardZones -}}
{{- if or (not $zone.zone) (not (kindIs "slice" $zone.forwarders)) (not $zone.forwarders) }}
powerdns-recursor: forwardZones[{{ $i }}]
    The key "zone" and a list "forwarders" are required.
{{- end -}}
{{- end -}}
{{- $names := list -}}
{{- range $i, $rpz := .Values.rpzs -}}
{{- $name := toString (default "" $rpz.name) -}}
{{- if and $rpz.addresses $rpz.content }}
powerdns-recursor: rpzs[{{ $i }}]
    Set only one of "addresses" and "content".
{{- else if and $rpz.content (not (regexMatch "^[A-Za-z0-9_.-]+$" $name)) }}
powerdns-recursor: rpzs[{{ $i }}].name
    A name is required. It consists of letters, digits, and the characters _ . -
{{- else if and (not $rpz.content) (not $rpz.addresses) (not (hasPrefix "/" $name)) }}
powerdns-recursor: rpzs[{{ $i }}]
    Set "addresses" or "content", or use the path of a file as the name.
{{- end -}}
{{- if has $name $names }}
powerdns-recursor: rpzs[{{ $i }}].name
    The name "{{ $name }}" is used twice.
{{- end -}}
{{- $names = append $names $name -}}
{{- end -}}
{{- end -}}

{{/* Validate values of PowerDNS Recursor - DNSSEC */}}
{{- define "powerdns-recursor.validateValues.dnssec" -}}
{{- if not (has .Values.dnssec.validation (list "off" "process-no-validate" "process" "log-fail" "validate")) }}
powerdns-recursor: dnssec.validation
    Must be "off", process-no-validate, process, log-fail or validate. Quote "off", because it is a boolean in YAML.
{{- end -}}
{{- range $i, $anchor := .Values.dnssec.trustAnchors -}}
{{- if or (not $anchor.name) (not (kindIs "slice" $anchor.dsrecords)) }}
powerdns-recursor: dnssec.trustAnchors[{{ $i }}]
    The key "name" and a list "dsrecords" are required.
{{- end -}}
{{- end -}}
{{- range $i, $anchor := .Values.dnssec.negativeTrustAnchors -}}
{{- if not $anchor.name }}
powerdns-recursor: dnssec.negativeTrustAnchors[{{ $i }}]
    The key "name" is required.
{{- end -}}
{{- end -}}
{{- if and .Values.dns64Prefix (not (hasSuffix "/96" .Values.dns64Prefix)) }}
powerdns-recursor: dns64Prefix
    Must be an IPv6 network with 96 bits, e.g. 64:ff9b::/96
{{- end -}}
{{- end -}}

{{/* Validate values of PowerDNS Recursor - Web server */}}
{{- define "powerdns-recursor.validateValues.webserver" -}}
{{- if not .Values.listenAddresses }}
powerdns-recursor: listenAddresses
    At least one address is required.
{{- end -}}
{{- if and .Values.metrics.enabled (not .Values.webserver.enabled) }}
powerdns-recursor: metrics.enabled
    The metrics need webserver.enabled=true.
{{- end -}}
{{- if and .Values.webserver.enabled (eq (toString .Values.containerPorts.dns) (toString .Values.containerPorts.http)) }}
powerdns-recursor: containerPorts.http
    The port is also used by containerPorts.dns.
{{- end -}}
{{- end -}}

{{/* Validate values of PowerDNS Recursor - Resources */}}
{{- define "powerdns-recursor.validateValues.resources" -}}
{{- if and .Values.pdb.create .Values.pdb.minAvailable .Values.pdb.maxUnavailable }}
powerdns-recursor: pdb.minAvailable, pdb.maxUnavailable
    Set only one of them.
{{- end -}}
{{- if and .Values.autoscaling.hpa.enabled (not (or .Values.autoscaling.hpa.targetCPU .Values.autoscaling.hpa.targetMemory)) }}
powerdns-recursor: autoscaling.hpa.targetCPU, autoscaling.hpa.targetMemory
    Set at least one of them.
{{- end -}}
{{- end -}}
