{{- /*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/*
Configuration of DNSdist in Lua. The order of the rules matters: the first one that sends a query to a pool, answers or drops it ends the processing
*/}}
{{- define "powerdns-dnsdist.configuration" -}}
{{- $lua := "powerdns-dnsdist.lua" -}}
{{- $ports := .Values.containerPorts -}}
-- Access control
setACL({{ include $lua .Values.acl.allowedNetworks }})
{{- range .Values.acl.blockedNetworks }}
addACL({{ printf "!%s" . | include $lua }})
{{- end }}

-- Logging
setVerbose({{ .Values.logging.verbose }})
setVerboseHealthChecks({{ .Values.logging.verbose }})

-- Addresses to listen on, without IPv6 if the pod does not have it
local function listen(port)
    local addresses = {}
    local ipv6 = io.open("/proc/net/if_inet6", "r")
    local hasIPv6 = ipv6 ~= nil and ipv6:read(1) ~= nil
    if ipv6 ~= nil then
        ipv6:close()
    end
    for _, address in ipairs({{ include $lua .Values.listenAddresses }}) do
        if not address:find(":", 1, true) then
            table.insert(addresses, address .. ":" .. port)
        elseif hasIPv6 then
            table.insert(addresses, "[" .. address .. "]:" .. port)
        end
    end
    return addresses
end
{{- with .Values.listeners }}
{{- if .dns.enabled }}

for i, address in ipairs(listen({{ $ports.dns }})) do
    -- setLocal() replaces the default address
    if i == 1 then
        setLocal(address)
    else
        addLocal(address)
    end
end
{{- end }}
{{- $files := "\"/certs/tls/tls.crt\", \"/certs/tls/tls.key\"" }}
{{- if .dot.enabled }}

for _, address in ipairs(listen({{ $ports.dot }})) do
    addTLSLocal(address, {{ $files }}, {minTLSVersion = {{ include $lua .dot.minTLSVersion }}})
end
{{- end }}
{{- if .doh.enabled }}

for _, address in ipairs(listen({{ $ports.doh }})) do
    addDOHLocal(address, {{ if .doh.plainText }}nil, nil{{ else }}{{ $files }}{{ end }}, {{ include $lua .doh.paths }}, {
        {{- if not .doh.plainText }}
        minTLSVersion = {{ include $lua .doh.minTLSVersion }},
        {{- end }}
        trustForwardedForHeader = {{ .doh.trustForwardedFor }}
    })
end
{{- end }}
{{- if .doq.enabled }}

for _, address in ipairs(listen({{ $ports.doq }})) do
    addDOQLocal(address, {{ $files }}, {idleTimeout = {{ .doq.idleTimeout }}})
end
{{- end }}
{{- if .doh3.enabled }}

for _, address in ipairs(listen({{ $ports.doh3 }})) do
    addDOH3Local(address, {{ $files }}, {idleTimeout = {{ .doh3.idleTimeout }}})
end
{{- end }}
{{- if .dnscrypt.enabled }}

for _, address in ipairs(listen({{ $ports.dnscrypt }})) do
    addDNSCryptBind(address, {{ include $lua .dnscrypt.providerName }}, "/certs/dnscrypt/resolver.cert", "/certs/dnscrypt/resolver.key")
end
{{- end }}
{{- end }}
{{- if or (include "powerdns-dnsdist.tls.enabled" .) .Values.listeners.dnscrypt.enabled }}

-- Load renewed certificates
local lastReload = os.time()
addMaintenanceCallback(function()
    if os.time() - lastReload >= {{ .Values.tls.reloadInterval }} then
        lastReload = os.time()
        reloadAllCertificates()
    end
end)
{{- end }}
{{- if .Values.webserver.enabled }}

-- Web server
webserver({{ printf "0.0.0.0:%v" $ports.http | include $lua }})
setWebserverConfig({
    password = hashPassword(os.getenv("DNSDIST_WEBSERVER_PASSWORD")),
    apiKey = hashPassword(os.getenv("DNSDIST_WEBSERVER_API_KEY")),
    acl = {{ join ", " .Values.webserver.allowedNetworks | include $lua }}
})
{{- end }}
{{- if .Values.console.enabled }}

-- Console
setKey(os.getenv("DNSDIST_CONSOLE_KEY"))
controlSocket("127.0.0.1:5199")
{{- end }}

-- Servers with a name. Their addresses are resolved again regularly
local names = {}

local function updateServers(entry, addresses)
    if #addresses == 0 then
        -- Keep the known addresses while the name cannot be resolved
        warnlog("Cannot resolve the server " .. entry.host)
        return
    end
    local current = {}
    for _, address in ipairs(addresses) do
        local ip = address:toString()
        current[ip] = true
        if entry.servers[ip] == nil then
            local options = {}
            for key, value in pairs(entry.options) do
                options[key] = value
            end
            options.name = options.name or entry.host
            options.address = (ip:find(":", 1, true) and "[" .. ip .. "]" or ip) .. ":" .. entry.port
            entry.servers[ip] = newServer(options)
        end
    end
    for ip, server in pairs(entry.servers) do
        if not current[ip] then
            rmServer(server)
            entry.servers[ip] = nil
        end
    end
end

local function resolve(entry)
    entry.last = os.time()
    getAddressInfo(entry.host, function(_, addresses)
        updateServers(entry, addresses)
    end)
end

addMaintenanceCallback(function()
    for _, entry in ipairs(names) do
        -- Try each second until the first answer
        if next(entry.servers) == nil or os.time() - entry.last >= {{ .Values.resolveInterval }} then
            resolve(entry)
        end
    end
end)

local function addServer(host, port, options)
    local entry = {host = host, port = port, options = options, servers = {}}
    table.insert(names, entry)
    resolve(entry)
end

-- Pools
setServFailWhenNoServer({{ .Values.servFailWhenNoServer }})
{{- if and .Values.cache.enabled .Values.cache.staleTTL }}
setStaleCacheEntriesTTL({{ .Values.cache.staleTTL }})
{{- end }}
{{- range $pool := .Values.pools }}
{{- $name := include $lua $pool.name }}

{{- range $server := $pool.servers }}
{{- $options := merge (dict "pool" $pool.name) (omit $server "address" "port") (default dict $pool.serverOptions) }}
{{- $port := default 53 $server.port }}
{{- if contains ":" $server.address }}
newServer({{ set $options "address" (printf "[%s]:%v" $server.address $port) | include $lua }})
{{- else if regexMatch "^[0-9.]+$" $server.address }}
newServer({{ set $options "address" (printf "%s:%v" $server.address $port) | include $lua }})
{{- else }}
addServer({{ include $lua $server.address }}, {{ $port }}, {{ include $lua $options }})
{{- end }}
{{- end }}
{{- if $pool.policy }}
setPoolServerPolicy({{ $pool.policy }}, {{ $name }})
{{- end }}
{{- if and $.Values.cache.enabled (ne (toString $pool.cache) "false") }}
{{- with $.Values.cache }}
getPool({{ $name }}):setCache(newPacketCache({{ .maxEntries }}, {
    maxTTL = {{ .maxTTL }},
    minTTL = {{ .minTTL }},
    maxNegativeTTL = {{ .maxNegativeTTL }},
    temporaryFailureTTL = {{ .temporaryFailureTTL }},
    keepStaleData = {{ gt (int .staleTTL) 0 }}
}))
{{- end }}
{{- end }}
{{- end }}
{{- if .Values.logging.queries }}

addAction(AllRule(), LogAction("", false, false, false, false, true), {name = "log-queries"})
{{- end }}
{{- if .Values.logging.responses }}
addResponseAction(AllRule(), LogResponseAction("", false, false, false, true), {name = "log-responses"})
{{- end }}
{{- if .Values.dropChaosQueries }}

addAction(QClassRule(DNSClass.CHAOS), DropAction(), {name = "drop-chaos"})
{{- end }}
{{- if .Values.dropAnyQueries }}

addAction(QTypeRule(DNSQType.ANY), DropAction(), {name = "drop-any"})
{{- end }}
{{- with .Values.rateLimit }}
{{- if .enabled }}

-- Limits for each client
{{- if .delayQPS }}
addAction(MaxQPSIPRule({{ .delayQPS }}, {{ .ipv4PrefixLength }}, {{ .ipv6PrefixLength }}), DelayAction({{ .delayMilliseconds }}), {name = "delay"})
{{- end }}
{{- if .dropQPS }}
addAction(MaxQPSIPRule({{ .dropQPS }}, {{ .ipv4PrefixLength }}, {{ .ipv6PrefixLength }}), DropAction(), {name = "drop"})
{{- end }}
{{- end }}
{{- end }}
{{- if .Values.blocklist.enabled }}

-- Blocklist
local blocked = newSuffixMatchNode()
for line in io.lines("/blocklist/blocklist.txt") do
    local domain = line:match("^%s*([^%s#]+)")
    if domain ~= nil and not pcall(function() blocked:add(newDNSName(domain)) end) then
        warnlog("Ignoring the invalid domain " .. domain .. " in the blocklist")
    end
end
{{- $actions := dict "NXDomain" "RCodeAction(DNSRCode.NXDOMAIN)" "NoData" "RCodeAction(DNSRCode.NOERROR)" "Refused" "RCodeAction(DNSRCode.REFUSED)" "ServFail" "RCodeAction(DNSRCode.SERVFAIL)" "Drop" "DropAction()" }}
addAction(SuffixMatchNodeRule(blocked, true), {{ get $actions .Values.blocklist.action }}, {name = "blocklist"})
{{- end }}
{{- if .Values.extraConfiguration }}

-- Additional configuration
{{ include "common.tplvalues.render" (dict "value" .Values.extraConfiguration "context" $) }}
{{- end }}

-- Routing
{{- range $rule := .Values.routingRules }}
{{- $values := list }}
{{- range $rule.values }}
{{- $values = append $values (toString .) }}
{{- end }}
{{- $match := "" }}
{{- if eq $rule.type "suffix" }}
{{- $match = printf "QNameSuffixRule(%s)" (include $lua $values) }}
{{- else if eq $rule.type "netmask" }}
{{- $match = printf "NetmaskGroupRule(%s)" (include $lua $values) }}
{{- else }}
{{- $rules := list }}
{{- range $values }}
{{- $rules = append $rules (printf "%s(%s)" (ternary "QNameRule" "QTypeRule" (eq $rule.type "qname")) (include $lua .)) }}
{{- end }}
{{- $match = printf "OrRule({%s})" (join ", " $rules) }}
{{- end }}
addAction({{ $match }}, PoolAction({{ include $lua $rule.pool }}){{ if $rule.name }}, {name = {{ include $lua $rule.name }}}{{ end }})
{{- end }}
addAction(AllRule(), PoolAction({{ include "powerdns-dnsdist.defaultPool" . | include $lua }}), {name = "default"})
{{- end -}}
