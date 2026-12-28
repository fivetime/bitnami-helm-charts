{{- /*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/*
Return the proper PowerDNS Auth image name
*/}}
{{- define "powerdns-auth.image" -}}
{{- include "common.images.image" (dict "imageRoot" .Values.image "global" .Values.global) -}}
{{- end -}}

{{/*
Return the image with the client of the database
*/}}
{{- define "powerdns-auth.databaseClient.image" -}}
{{- include "common.images.image" (dict "imageRoot" (get .Values.databaseClient .Values.database.type).image "global" .Values.global) -}}
{{- end -}}

{{/*
Return the proper Docker Image Registry Secret Names
*/}}
{{- define "powerdns-auth.imagePullSecrets" -}}
{{- include "common.images.renderPullSecrets" (dict "images" (list .Values.image .Values.databaseClient.postgresql.image .Values.databaseClient.mysql.image) "context" $) -}}
{{- end -}}

{{/*
Create the name of the service account to use
*/}}
{{- define "powerdns-auth.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
    {{ default (include "common.names.fullname" .) .Values.serviceAccount.name }}
{{- else -}}
    {{ default "default" .Values.serviceAccount.name }}
{{- end -}}
{{- end -}}

{{/*
Name of the ConfigMap with the configuration
*/}}
{{- define "powerdns-auth.configmapName" -}}
{{- if .Values.existingConfigmap -}}
    {{- tpl .Values.existingConfigmap . -}}
{{- else -}}
    {{- include "common.names.fullname" . -}}
{{- end -}}
{{- end -}}

{{/*
Name of the secret with the passwords of the web server
*/}}
{{- define "powerdns-auth.secretName" -}}
{{- if .Values.existingSecret -}}
    {{- tpl .Values.existingSecret . -}}
{{- else -}}
    {{- include "common.names.fullname" . -}}
{{- end -}}
{{- end -}}

{{/*
Name of the secret for ingress.hostname
*/}}
{{- define "powerdns-auth.ingress.secretName" -}}
{{- printf "%s-tls" (tpl .Values.ingress.hostname . | replace "*." "") -}}
{{- end -}}

{{/*
Reference to a password: in the existing secret, or in the secret of this chart
{{ include "powerdns-auth.secretKeyRef" (dict "existingSecret" .Values.path.existingSecret "existingKey" "key" "key" "key" "context" $) }}
*/}}
{{- define "powerdns-auth.secretKeyRef" -}}
secretKeyRef:
{{- if .existingSecret }}
  name: {{ tpl .existingSecret .context }}
  key: {{ .existingKey }}
{{- else }}
  name: {{ include "common.names.fullname" .context }}
  key: {{ .key }}
{{- end }}
{{- end -}}

{{/*
Database port
*/}}
{{- define "powerdns-auth.database.port" -}}
{{- .Values.externalDatabase.port | default (ternary 3306 5432 (eq .Values.database.type "mysql")) -}}
{{- end -}}

{{/*
Password of the database, in the variable that the client library reads. This avoids special characters in pdns.conf
*/}}
{{- define "powerdns-auth.databasePasswordEnv" -}}
- name: {{ ternary "MYSQL_PWD" "PGPASSWORD" (eq .Values.database.type "mysql") }}
  valueFrom: {{- include "powerdns-auth.secretKeyRef" (dict "existingSecret" .Values.externalDatabase.existingSecret "existingKey" .Values.externalDatabase.existingSecretPasswordKey "key" "database-password" "context" $) | nindent 4 }}
{{- end -}}

{{/*
Settings of PowerDNS. The init container adds the addresses to listen on and the passwords in include-dir
*/}}
{{- define "powerdns-auth.configuration" -}}
{{- $backend := ternary "gmysql" "gpgsql" (eq .Values.database.type "mysql") -}}
{{- $configuration := dict
  "launch" (ternary (list "geoip" $backend) (list $backend) .Values.geoip.enabled)
  "include-dir" "/etc/pdns.d"
  "local-port" .Values.containerPorts.dns
  "version-string" "anonymous"
  "security-poll-suffix" ""
  "disable-syslog" true
  "write-pid" false
  "loglevel" .Values.logging.level
  "log-dns-queries" .Values.logging.queries
  "receiver-threads" .Values.receiverThreads
  "distributor-threads" .Values.distributorThreads
  "reuseport" true
  "cache-ttl" .Values.cache.packetTTL
  "query-cache-ttl" .Values.cache.queryTTL
  "negquery-cache-ttl" .Values.cache.negativeTTL
  "zone-cache-refresh-interval" .Values.cache.zoneRefreshInterval
  "primary" .Values.primary
  "secondary" .Values.secondary
  "allow-axfr-ips" .Values.zoneTransfer.allowedNetworks
  "allow-notify-from" .Values.notify.allowedNetworks
  "also-notify" .Values.notify.servers
  "edns-subnet-processing" .Values.ednsSubnetProcessing
  "enable-lua-records" .Values.luaRecords.enabled
  "webserver" .Values.webserver.enabled
-}}
{{- $_ := set $configuration (printf "%s-host" $backend) (tpl .Values.externalDatabase.host .) -}}
{{- $_ := set $configuration (printf "%s-port" $backend) (include "powerdns-auth.database.port" .) -}}
{{- $_ := set $configuration (printf "%s-dbname" $backend) .Values.externalDatabase.database -}}
{{- $_ := set $configuration (printf "%s-user" $backend) .Values.externalDatabase.user -}}
{{- $_ := set $configuration (printf "%s-dnssec" $backend) true -}}
{{- if .Values.luaRecords.enabled -}}
{{- $_ := set $configuration "enable-lua-record-updates" .Values.luaRecords.allowUpdates -}}
{{- $_ := set $configuration "lua-records-exec-limit" .Values.luaRecords.execLimit -}}
{{- end -}}
{{- if .Values.dnsUpdate.enabled -}}
{{- $_ := set $configuration "dnsupdate" true -}}
{{- $_ := set $configuration "allow-dnsupdate-from" .Values.dnsUpdate.allowedNetworks -}}
{{- $_ := set $configuration "dnsupdate-require-tsig" .Values.dnsUpdate.requireTsig -}}
{{- end -}}
{{- if .Values.geoip.enabled -}}
{{- $_ := set $configuration "geoip-database-files" (join " " .Values.geoip.databaseFiles) -}}
{{- if .Values.geoip.zones -}}
{{- $_ := set $configuration "geoip-zones-file" "/etc/powerdns/geoip-zones.yaml" -}}
{{- end -}}
{{- end -}}
{{- if .Values.webserver.enabled -}}
{{- $_ := set $configuration "webserver-address" "0.0.0.0" -}}
{{- $_ := set $configuration "webserver-port" .Values.containerPorts.http -}}
{{- $_ := set $configuration "webserver-allow-from" .Values.webserver.allowedNetworks -}}
{{- $_ := set $configuration "api" true -}}
{{- end -}}
{{- $extra := include "common.tplvalues.render" (dict "value" .Values.extraConfiguration "context" $) | fromYaml -}}
{{- range $key, $value := mergeOverwrite $configuration $extra }}
{{ $key }}={{ include "powerdns-auth.value" $value }}
{{- end -}}
{{- end -}}

{{/*
Write a value in the way of pdns.conf
{{ include "powerdns-auth.value" .Values.path.to.the.value }}
*/}}
{{- define "powerdns-auth.value" -}}
{{- if kindIs "bool" . -}}
    {{- ternary "yes" "no" . -}}
{{- else if kindIs "slice" . -}}
    {{- join "," . -}}
{{- else if and (kindIs "float64" .) (eq (floor .) .) -}}
    {{- int64 . -}}
{{- else if not (kindIs "invalid" .) -}}
    {{- . -}}
{{- end -}}
{{- end -}}

{{/*
Compile all validation errors into a single message
*/}}
{{- define "powerdns-auth.validateValues" -}}
{{- $messages := list -}}
{{- $messages = append $messages (include "powerdns-auth.validateValues.database" .) -}}
{{- $messages = append $messages (include "powerdns-auth.validateValues.tsig" .) -}}
{{- $messages = append $messages (include "powerdns-auth.validateValues.geoip" .) -}}
{{- $messages = append $messages (include "powerdns-auth.validateValues.webserver" .) -}}
{{- $messages = append $messages (include "powerdns-auth.validateValues.resources" .) -}}
{{- $messages = without $messages "" -}}
{{- if $messages -}}
{{- printf "\nVALUES VALIDATION:\n%s" (join "\n" $messages) | fail -}}
{{- end -}}
{{- end -}}

{{/* Validate values of PowerDNS Auth - Database */}}
{{- define "powerdns-auth.validateValues.database" -}}
{{- if not .Values.externalDatabase.host }}
powerdns-auth: externalDatabase.host
    The host of the database is required.
{{- end -}}
{{- if not (or .Values.externalDatabase.password .Values.externalDatabase.existingSecret) }}
powerdns-auth: externalDatabase.password, externalDatabase.existingSecret
    The password of the database is required.
{{- end -}}
{{- if .Values.dbInit.createDatabase -}}
{{- if not .Values.dbInit.enabled }}
powerdns-auth: dbInit.createDatabase
    This needs dbInit.enabled=true.
{{- end -}}
{{- if not (or .Values.dbInit.adminPassword .Values.dbInit.existingSecret) }}
powerdns-auth: dbInit.adminPassword, dbInit.existingSecret
    The password of the administrator is required to create the database.
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of PowerDNS Auth - TSIG */}}
{{- define "powerdns-auth.validateValues.tsig" -}}
{{- if and (or .Values.tsig.keys .Values.tsig.existingSecret) (not .Values.dbInit.enabled) }}
powerdns-auth: tsig
    The keys are written by the job, which needs dbInit.enabled=true.
{{- end -}}
{{- $names := list -}}
{{- range $i, $key := .Values.tsig.keys -}}
{{- $name := toString (default "" $key.name) -}}
{{- if not (regexMatch "^[a-z0-9_-]+([.][a-z0-9_-]+)*$" $name) }}
powerdns-auth: tsig.keys[{{ $i }}].name
    A name in lower case is required, without a dot at the end.
{{- end -}}
{{- if has $name $names }}
powerdns-auth: tsig.keys[{{ $i }}].name
    The name "{{ $name }}" is used twice.
{{- end -}}
{{- if not (has $key.algorithm (list "hmac-md5" "hmac-sha1" "hmac-sha224" "hmac-sha256" "hmac-sha384" "hmac-sha512")) }}
powerdns-auth: tsig.keys[{{ $i }}].algorithm
    Must be hmac-md5, hmac-sha1, hmac-sha224, hmac-sha256, hmac-sha384 or hmac-sha512.
{{- end -}}
{{- if not (regexMatch "^[A-Za-z0-9+/]+=*$" (toString (default "" $key.secret))) }}
powerdns-auth: tsig.keys[{{ $i }}].secret
    A secret in base64 is required.
{{- end -}}
{{- $names = append $names $name -}}
{{- end -}}
{{- end -}}

{{/* Validate values of PowerDNS Auth - GeoIP */}}
{{- define "powerdns-auth.validateValues.geoip" -}}
{{- if .Values.geoip.enabled -}}
{{- if not .Values.geoip.databaseFiles }}
powerdns-auth: geoip.databaseFiles
    At least one file is required.
{{- end -}}
{{- if not (or .Values.geoip.existingClaim .Values.extraVolumeMounts) }}
powerdns-auth: geoip.existingClaim
    A volume claim with the databases is required, or extraVolumes and extraVolumeMounts.
{{- end -}}
{{- range $i, $zone := .Values.geoip.zones -}}
{{- if not (and $zone.domain $zone.ttl $zone.records) }}
powerdns-auth: geoip.zones[{{ $i }}]
    The keys "domain", "ttl" and "records" are required.
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of PowerDNS Auth - Web server */}}
{{- define "powerdns-auth.validateValues.webserver" -}}
{{- if not .Values.listenAddresses }}
powerdns-auth: listenAddresses
    At least one address is required.
{{- end -}}
{{- if and .Values.metrics.enabled (not .Values.webserver.enabled) }}
powerdns-auth: metrics.enabled
    The metrics need webserver.enabled=true.
{{- end -}}
{{- if and .Values.ingress.enabled (not .Values.webserver.enabled) }}
powerdns-auth: ingress.enabled
    The Ingress needs webserver.enabled=true.
{{- end -}}
{{- if and .Values.webserver.enabled (eq (toString .Values.containerPorts.dns) (toString .Values.containerPorts.http)) }}
powerdns-auth: containerPorts.http
    The port is also used by containerPorts.dns.
{{- end -}}
{{- end -}}

{{/* Validate values of PowerDNS Auth - Resources */}}
{{- define "powerdns-auth.validateValues.resources" -}}
{{- if and .Values.pdb.create .Values.pdb.minAvailable .Values.pdb.maxUnavailable }}
powerdns-auth: pdb.minAvailable, pdb.maxUnavailable
    Set only one of them.
{{- end -}}
{{- if and .Values.autoscaling.hpa.enabled (not (or .Values.autoscaling.hpa.targetCPU .Values.autoscaling.hpa.targetMemory)) }}
powerdns-auth: autoscaling.hpa.targetCPU, autoscaling.hpa.targetMemory
    Set at least one of them.
{{- end -}}
{{- end -}}
