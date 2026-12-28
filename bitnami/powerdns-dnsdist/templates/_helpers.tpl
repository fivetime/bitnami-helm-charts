{{- /*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/*
Return the proper DNSdist image name
*/}}
{{- define "powerdns-dnsdist.image" -}}
{{- include "common.images.image" (dict "imageRoot" .Values.image "global" .Values.global) -}}
{{- end -}}

{{/*
Return the proper Docker Image Registry Secret Names
*/}}
{{- define "powerdns-dnsdist.imagePullSecrets" -}}
{{- include "common.images.renderPullSecrets" (dict "images" (list .Values.image) "context" $) -}}
{{- end -}}

{{/*
Create the name of the service account to use
*/}}
{{- define "powerdns-dnsdist.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
    {{ default (include "common.names.fullname" .) .Values.serviceAccount.name }}
{{- else -}}
    {{ default "default" .Values.serviceAccount.name }}
{{- end -}}
{{- end -}}

{{/*
Name of the ConfigMap with the configuration
*/}}
{{- define "powerdns-dnsdist.configmapName" -}}
{{- if .Values.existingConfigmap -}}
    {{- tpl .Values.existingConfigmap . -}}
{{- else -}}
    {{- include "common.names.fullname" . -}}
{{- end -}}
{{- end -}}

{{/*
Name of the ConfigMap with the blocklist
*/}}
{{- define "powerdns-dnsdist.blocklist.configmapName" -}}
{{- if .Values.blocklist.existingConfigmap -}}
    {{- tpl .Values.blocklist.existingConfigmap . -}}
{{- else -}}
    {{- printf "%s-blocklist" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
Name of the secret with the passwords
*/}}
{{- define "powerdns-dnsdist.secretName" -}}
{{- if .Values.existingSecret -}}
    {{- tpl .Values.existingSecret . -}}
{{- else -}}
    {{- include "common.names.fullname" . -}}
{{- end -}}
{{- end -}}

{{/*
Name of the secret with the certificate
*/}}
{{- define "powerdns-dnsdist.tls.secretName" -}}
{{- if .Values.tls.existingSecret -}}
    {{- tpl .Values.tls.existingSecret . -}}
{{- else -}}
    {{- printf "%s-tls" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
Return true if a listener needs the certificate
*/}}
{{- define "powerdns-dnsdist.tls.enabled" -}}
{{- with .Values.listeners -}}
{{- if or .dot.enabled (and .doh.enabled (not .doh.plainText)) .doq.enabled .doh3.enabled -}}
true
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Ports of the enabled listeners: a list of {name, key, protocol, appProtocol}. The key is the one in containerPorts and service.ports
*/}}
{{- define "powerdns-dnsdist.ports" -}}
{{- with .Values.listeners -}}
{{- if .dns.enabled }}
- {name: dns-udp, key: dns, protocol: UDP}
- {name: dns-tcp, key: dns, protocol: TCP}
{{- end }}
{{- if .dot.enabled }}
- {name: dot, key: dot, protocol: TCP}
{{- end }}
{{- if .doh.enabled }}
- {name: doh, key: doh, protocol: TCP, appProtocol: {{ ternary "kubernetes.io/h2c" "https" .doh.plainText }}}
{{- end }}
{{- if .doq.enabled }}
- {name: doq, key: doq, protocol: UDP}
{{- end }}
{{- if .doh3.enabled }}
- {name: doh3, key: doh3, protocol: UDP}
{{- end }}
{{- if .dnscrypt.enabled }}
- {name: dnscrypt-udp, key: dnscrypt, protocol: UDP}
- {name: dnscrypt-tcp, key: dnscrypt, protocol: TCP}
{{- end }}
{{- end -}}
{{- end -}}

{{/*
Name of the TCP port for the probes, empty if there is none
*/}}
{{- define "powerdns-dnsdist.probePort" -}}
{{- if .Values.webserver.enabled -}}
http
{{- else -}}
{{- range include "powerdns-dnsdist.ports" . | fromYamlArray -}}
{{- if eq .protocol "TCP" -}}
{{- .name -}}
{{- break -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Render a value as Lua. Strings are quoted, lists and maps become tables
{{ include "powerdns-dnsdist.lua" .Values.path }}
*/}}
{{- define "powerdns-dnsdist.lua" -}}
{{- if kindIs "string" . -}}
"{{ . | replace "\\" "\\\\" | replace "\"" "\\\"" | replace "\r" "\\r" | replace "\n" "\\n" }}"
{{- else if kindIs "slice" . -}}
{ {{- range $i, $value := . }}{{ if $i }}, {{ end }}{{ include "powerdns-dnsdist.lua" $value }}{{ end -}} }
{{- else if kindIs "map" . -}}
{ {{- $first := true }}{{ range $key, $value := . }}{{ if not $first }}, {{ end }}{{ $first = false }}[{{ include "powerdns-dnsdist.lua" $key }}] = {{ include "powerdns-dnsdist.lua" $value }}{{ end -}} }
{{- else if kindIs "invalid" . -}}
nil
{{- else -}}
{{ . }}
{{- end -}}
{{- end -}}

{{/*
Name of the pool for the queries that no rule matches
*/}}
{{- define "powerdns-dnsdist.defaultPool" -}}
{{- default (first .Values.pools).name .Values.defaultPool -}}
{{- end -}}

{{/*
Compile all validation errors into a single message
*/}}
{{- define "powerdns-dnsdist.validateValues" -}}
{{- $messages := list -}}
{{- if not .Values.existingConfigmap -}}
{{- $messages = append $messages (include "powerdns-dnsdist.validateValues.pools" .) -}}
{{- $messages = append $messages (include "powerdns-dnsdist.validateValues.rules" .) -}}
{{- end -}}
{{- $messages = append $messages (include "powerdns-dnsdist.validateValues.listeners" .) -}}
{{- $messages = append $messages (include "powerdns-dnsdist.validateValues.passwords" .) -}}
{{- $messages = append $messages (include "powerdns-dnsdist.validateValues.resources" .) -}}
{{- $messages = without $messages "" -}}
{{- if $messages -}}
{{- printf "\nVALUES VALIDATION:\n%s" (join "\n" $messages) | fail -}}
{{- end -}}
{{- end -}}

{{/* Validate values of DNSdist - Pools */}}
{{- define "powerdns-dnsdist.validateValues.pools" -}}
{{- $names := list -}}
{{- if not .Values.pools }}
powerdns-dnsdist: pools
    At least one pool with a server is required, e.g.
    --set pools[0].name=recursor,pools[0].servers[0].address=powerdns-recursor
{{- end -}}
{{- range $i, $pool := .Values.pools -}}
{{- if not (regexMatch "^[A-Za-z0-9_.-]+$" (toString (default "" $pool.name))) }}
powerdns-dnsdist: pools[{{ $i }}].name
    A name is required. It consists of letters, digits, and the characters _ . -
{{- else if has $pool.name $names }}
powerdns-dnsdist: pools[{{ $i }}].name
    The name "{{ $pool.name }}" is used twice.
{{- end -}}
{{- $names = append $names $pool.name -}}
{{- if not $pool.servers }}
powerdns-dnsdist: pools[{{ $i }}].servers
    At least one server is required.
{{- end -}}
{{- range $key := keys $pool | sortAlpha -}}
{{- if not (has $key (list "name" "servers" "policy" "serverOptions" "cache")) }}
powerdns-dnsdist: pools[{{ $i }}].{{ $key }}
    Unknown key. Options for newServer() belong to "servers" or "serverOptions".
{{- end -}}
{{- end -}}
{{- if and $pool.policy (not (has $pool.policy (list "leastOutstanding" "firstAvailable" "roundrobin" "wrandom" "whashed" "chashed"))) }}
powerdns-dnsdist: pools[{{ $i }}].policy
    Must be leastOutstanding, firstAvailable, roundrobin, wrandom, whashed or chashed.
{{- end -}}
{{- range $j, $server := $pool.servers -}}
{{- if not $server.address }}
powerdns-dnsdist: pools[{{ $i }}].servers[{{ $j }}].address
    An IP address or a name is required.
{{- else if not (or (regexMatch "^[A-Za-z0-9_]([A-Za-z0-9_.-]*[A-Za-z0-9_.])?$" $server.address) (regexMatch "^[0-9A-Fa-f:.]*:[0-9A-Fa-f:.]*:[0-9A-Fa-f:.]*$" $server.address)) }}
powerdns-dnsdist: pools[{{ $i }}].servers[{{ $j }}].address
    "{{ $server.address }}" is not an IP address or a name. The port belongs to the key "port".
{{- end -}}
{{- end -}}
{{- end -}}
{{- if and .Values.defaultPool (not (has .Values.defaultPool $names)) }}
powerdns-dnsdist: defaultPool
    The pool "{{ .Values.defaultPool }}" does not exist.
{{- end -}}
{{- end -}}

{{/* Validate values of DNSdist - Rules */}}
{{- define "powerdns-dnsdist.validateValues.rules" -}}
{{- $names := list -}}
{{- range .Values.pools -}}
{{- $names = append $names .name -}}
{{- end -}}
{{- range $i, $rule := .Values.routingRules -}}
{{- if not (has $rule.type (list "suffix" "qname" "qtype" "netmask")) }}
powerdns-dnsdist: routingRules[{{ $i }}].type
    Must be suffix, qname, qtype or netmask.
{{- end -}}
{{- if or (not $rule.values) (not (kindIs "slice" $rule.values)) }}
powerdns-dnsdist: routingRules[{{ $i }}].values
    A list with at least one value is required.
{{- end -}}
{{- if not (has $rule.pool $names) }}
powerdns-dnsdist: routingRules[{{ $i }}].pool
    The pool "{{ $rule.pool }}" does not exist.
{{- end -}}
{{- end -}}
{{- if not .Values.acl.allowedNetworks }}
powerdns-dnsdist: acl.allowedNetworks
    At least one network is required.
{{- end -}}
{{- if .Values.blocklist.enabled -}}
{{- if not (has .Values.blocklist.action (list "NXDomain" "NoData" "Refused" "ServFail" "Drop")) }}
powerdns-dnsdist: blocklist.action
    Must be NXDomain, NoData, Refused, ServFail or Drop.
{{- end -}}
{{- if not (or .Values.blocklist.domains .Values.blocklist.existingConfigmap) }}
powerdns-dnsdist: blocklist.domains
    Set blocklist.domains or blocklist.existingConfigmap.
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of DNSdist - Listeners */}}
{{- define "powerdns-dnsdist.validateValues.listeners" -}}
{{- $ports := include "powerdns-dnsdist.ports" . | fromYamlArray -}}
{{- if not $ports }}
powerdns-dnsdist: listeners
    At least one listener is required.
{{- end -}}
{{- if not .Values.listenAddresses }}
powerdns-dnsdist: listenAddresses
    At least one address is required.
{{- end -}}
{{- $all := $ports -}}
{{- if .Values.webserver.enabled -}}
{{- $all = append $all (dict "name" "http" "key" "http" "protocol" "TCP") -}}
{{- end -}}
{{- $used := dict -}}
{{- range $all -}}
{{- $id := printf "%v/%s" (get $.Values.containerPorts .key) .protocol -}}
{{- if hasKey $used $id }}
powerdns-dnsdist: containerPorts.{{ .key }}
    The port {{ $id }} is also used by containerPorts.{{ get $used $id }}.
{{- end -}}
{{- $_ := set $used $id .key -}}
{{- end -}}
{{- $used = dict -}}
{{- range $ports -}}
{{- $id := printf "%v/%s" (get $.Values.service.ports .key) .protocol -}}
{{- if hasKey $used $id }}
powerdns-dnsdist: service.ports.{{ .key }}
    The port {{ $id }} is also used by service.ports.{{ get $used $id }}.
{{- end -}}
{{- $_ := set $used $id .key -}}
{{- end -}}
{{- if and (include "powerdns-dnsdist.tls.enabled" .) (not (or .Values.tls.existingSecret (and .Values.tls.cert .Values.tls.key))) }}
powerdns-dnsdist: tls.existingSecret
    DNS over TLS, HTTPS, QUIC and HTTP/3 need a certificate. Set tls.existingSecret, or tls.cert and tls.key.
{{- end -}}
{{- with .Values.listeners.doh -}}
{{- if and .enabled (not .paths) }}
powerdns-dnsdist: listeners.doh.paths
    At least one path is required.
{{- end -}}
{{- end -}}
{{- with .Values.listeners.dnscrypt -}}
{{- if .enabled -}}
{{- if not (hasPrefix "2." .providerName) }}
powerdns-dnsdist: listeners.dnscrypt.providerName
    The name of the provider is required, e.g. 2.dnscrypt-cert.example.com
{{- end -}}
{{- if not .existingSecret }}
powerdns-dnsdist: listeners.dnscrypt.existingSecret
    A secret with the keys resolver.cert and resolver.key is required.
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of DNSdist - Passwords */}}
{{- define "powerdns-dnsdist.validateValues.passwords" -}}
{{- if and .Values.console.key (not .Values.existingSecret) (not (regexMatch "^[A-Za-z0-9+/]{43}=$" .Values.console.key)) }}
powerdns-dnsdist: console.key
    Must be 32 bytes, base64 encoded. Create one with: openssl rand -base64 32
{{- end -}}
{{- if and .Values.metrics.enabled (not .Values.webserver.enabled) }}
powerdns-dnsdist: metrics.enabled
    The metrics need webserver.enabled=true.
{{- end -}}
{{- end -}}

{{/* Validate values of DNSdist - Resources */}}
{{- define "powerdns-dnsdist.validateValues.resources" -}}
{{- if and .Values.pdb.create .Values.pdb.minAvailable .Values.pdb.maxUnavailable }}
powerdns-dnsdist: pdb.minAvailable, pdb.maxUnavailable
    Set only one of them.
{{- end -}}
{{- if and .Values.autoscaling.hpa.enabled (not (or .Values.autoscaling.hpa.targetCPU .Values.autoscaling.hpa.targetMemory)) }}
powerdns-dnsdist: autoscaling.hpa.targetCPU, autoscaling.hpa.targetMemory
    Set at least one of them.
{{- end -}}
{{- end -}}
