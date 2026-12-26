{{/*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/* Return the proper Ceph image name */}}
{{- define "ceph-mon.image" -}}
{{- include "common.images.image" (dict "imageRoot" .Values.image "global" .Values.global) -}}
{{- end -}}

{{/* Return the proper Docker Image Registry Secret Names */}}
{{- define "ceph-mon.imagePullSecrets" -}}
{{- include "common.images.renderPullSecrets" (dict "images" (list .Values.image) "context" .) -}}
{{- end -}}

{{/* Create the name of the service account to use */}}
{{- define "ceph-mon.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (include "common.names.fullname" .) .Values.serviceAccount.name -}}
{{- else -}}
{{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{/*
Annotations of an object, merged with commonAnnotations. Nothing when there are none
Usage: include "ceph-mon.annotations" (dict "annotations" (list .Values.x .Values.y) "context" $)
*/}}
{{- define "ceph-mon.annotations" -}}
{{- $annotations := include "common.tplvalues.merge" (dict "values" (append .annotations .context.Values.commonAnnotations) "context" .context) | fromYaml -}}
{{- if $annotations -}}
annotations: {{- toYaml $annotations | nindent 2 }}
{{- end -}}
{{- end -}}

{{/*
Name of the objects of a monitor: <fullname>-<monitor>
Kubernetes adds a hash to the name of a StatefulSet in a label of its pods, which leaves 52 characters. The fullname is
shortened rather than the name of the monitor, so that two monitors never get the same name
Usage: include "ceph-mon.mon.fullname" (dict "mon" $mon "context" $)
*/}}
{{- define "ceph-mon.mon.fullname" -}}
{{- $name := toString .mon.name -}}
{{- $prefix := include "common.names.fullname" .context | trunc (int (max 1 (sub 51 (len $name)))) | trimSuffix "-" -}}
{{- printf "%s-%s" $prefix $name -}}
{{- end -}}

{{/*
Labels that select the pod of a monitor. A StatefulSet does not allow changing them
Usage: include "ceph-mon.mon.matchLabels" (dict "mon" $mon "context" $)
*/}}
{{- define "ceph-mon.mon.matchLabels" -}}
{{- $podLabels := include "common.tplvalues.merge" (dict "values" (list .context.Values.podLabels .context.Values.commonLabels) "context" .context) -}}
{{ include "common.labels.matchLabels" (dict "customLabels" $podLabels "context" .context) }}
app.kubernetes.io/component: mon
ceph-mon.fivetime.io/mon: {{ .mon.name | quote }}
{{- end -}}

{{/*
Write an address the way Ceph parses it. An IPv6 address needs brackets: without them Ceph reads the port as part of the
address and reports no error
*/}}
{{- define "ceph-mon.address" -}}
{{- $address := toString (. | default "") -}}
{{- if contains ":" $address -}}
{{- printf "[%s]" $address -}}
{{- else -}}
{{- $address -}}
{{- end -}}
{{- end -}}

{{/*
Addresses of the monitors of the chart. They never change, so a monitor without data finds the others with them even when
the configured addresses are outdated. A new monitor also takes the addresses it advertises from here
*/}}
{{- define "ceph-mon.monHost" -}}
{{- $addresses := list -}}
{{- range .Values.mons -}}
{{- $address := include "ceph-mon.address" .loadBalancerIP -}}
{{- if $.Values.msgr1.enabled -}}
{{- $addresses = append $addresses (printf "[v2:%s:3300,v1:%s:6789]" $address $address) -}}
{{- else -}}
{{- $addresses = append $addresses (printf "v2:%s:3300" $address) -}}
{{- end -}}
{{- end -}}
{{- join "," $addresses -}}
{{- end -}}

{{/* Environment variables used by the arguments of ceph-mon */}}
{{- define "ceph-mon.envVars" -}}
- name: POD_IP
  valueFrom:
    fieldRef:
      fieldPath: status.podIP
- name: FSID
  {{- if .Values.cluster.fsid }}
  value: {{ .Values.cluster.fsid | quote }}
  {{- else }}
  valueFrom:
    secretKeyRef:
      name: {{ include "common.tplvalues.render" (dict "value" .Values.cluster.existingFsidSecret "context" .) }}
      key: {{ .Values.cluster.existingFsidSecretKey }}
  {{- end }}
{{- with .Values.cluster.config }}
- name: MON_HOST
  {{- if .monHost }}
  value: {{ .monHost | quote }}
  {{- else }}
  valueFrom:
    secretKeyRef:
      name: {{ include "common.tplvalues.render" (dict "value" .existingSecret "context" $) }}
      key: {{ .existingSecretMonHostKey }}
  {{- end }}
- name: MON_INITIAL_MEMBERS
  {{- if .monHost }}
  value: {{ .monInitialMembers | quote }}
  {{- else }}
  valueFrom:
    secretKeyRef:
      name: {{ include "common.tplvalues.render" (dict "value" .existingSecret "context" $) }}
      key: {{ .existingSecretMonInitialMembersKey }}
  {{- end }}
{{- end }}
{{- end -}}

{{/*
Arguments of ceph-mon that are the same for the creation of the data and for the monitor
Usage: include "ceph-mon.commonArgs" (dict "mon" $mon "context" $)
*/}}
{{- define "ceph-mon.commonArgs" -}}
- {{ printf "--id=%s" .mon.name | quote }}
- --fsid=$(FSID)
- {{ printf "--keyring=/etc/ceph/keyring-store/%s" .context.Values.cluster.keyring.existingSecretKey | quote }}
- {{ printf "--mon-host=%s,$(MON_HOST)" (include "ceph-mon.monHost" .context) | quote }}
- --mon-initial-members=$(MON_INITIAL_MEMBERS)
- {{ printf "--public-addr=%s" (include "ceph-mon.address" .mon.loadBalancerIP) | quote }}
- --public-bind-addr=$(POD_IP)
{{- if not .context.Values.msgr1.enabled }}
- --ms-bind-msgr1=false
{{- end }}
{{- end -}}

{{/* Data directory of a monitor in its container */}}
{{- define "ceph-mon.mon.dataDir" -}}
{{- printf "/var/lib/ceph/mon/ceph-%s" .name -}}
{{- end -}}

{{/* Compile all warnings into a single message, and call fail */}}
{{- define "ceph-mon.validateValues" -}}
{{- $messages := list -}}
{{- $messages := append $messages (include "ceph-mon.validateValues.mons" .) -}}
{{- $messages := append $messages (include "ceph-mon.validateValues.cluster" .) -}}
{{- $messages := append $messages (include "ceph-mon.validateValues.persistence" .) -}}
{{- $messages := without $messages "" -}}
{{- $message := join "\n" $messages -}}
{{- if $message -}}
{{-   printf "\nVALUES VALIDATION:\n%s" $message | fail -}}
{{- end -}}
{{- end -}}

{{/* Validate the monitors */}}
{{- define "ceph-mon.validateValues.mons" -}}
{{- if not .Values.mons }}
ceph-mon: mons
    Add at least one monitor with a `name` and a `loadBalancerIP`.
{{- end -}}
{{- $names := list -}}
{{- $addresses := list -}}
{{- range $i, $mon := .Values.mons -}}
{{- $name := toString $mon.name -}}
{{- if or (not (kindIs "string" $mon.name)) (not (regexMatch "^[a-z0-9]([-a-z0-9]{0,28}[a-z0-9])?$" $name)) }}
ceph-mon: mons[{{ $i }}].name
    The name has to be a string of at most 30 lower case letters, digits and "-",
    and start and end with a letter or a digit.
{{- else if has $name $names }}
ceph-mon: mons[{{ $i }}].name
    The name "{{ $name }}" is used twice.
{{- end -}}
{{- $names = append $names $name -}}
{{- $address := toString ($mon.loadBalancerIP | default "") -}}
{{- if not (regexMatch "^([0-9]{1,3}(\\.[0-9]{1,3}){3}|[0-9a-fA-F:.]*:[0-9a-fA-F:.]*)$" $address) }}
ceph-mon: mons[{{ $i }}].loadBalancerIP
    Set an IPv4 or IPv6 address, without brackets and port. A monitor cannot start
    without knowing its address.
{{- else if has $address $addresses }}
ceph-mon: mons[{{ $i }}].loadBalancerIP
    The address {{ $address }} is used twice.
{{- end -}}
{{- $addresses = append $addresses $address -}}
{{- end -}}
{{- end -}}

{{/* Validate the settings of the Ceph cluster */}}
{{- define "ceph-mon.validateValues.cluster" -}}
{{- with .Values.cluster -}}
{{- if not (or .fsid .existingFsidSecret) }}
ceph-mon: cluster.fsid
    Set cluster.fsid or cluster.existingFsidSecret.
{{- end -}}
{{- if not .keyring.existingSecret }}
ceph-mon: cluster.keyring.existingSecret
    Set the name of a Secret with the keyring of the monitors.
{{- end -}}
{{- if not (or .config.monHost .config.existingSecret) }}
ceph-mon: cluster.config
    Set cluster.config.existingSecret, or cluster.config.monHost and
    cluster.config.monInitialMembers.
{{- end -}}
{{- if .config.monHost -}}
{{- if not .config.monInitialMembers }}
ceph-mon: cluster.config.monInitialMembers
    Set the names of the existing monitors. Without them, the monitors of the chart
    could start a second cluster with the same ID.
{{- end -}}
{{- $members := splitList "," (nospace (toString .config.monInitialMembers)) -}}
{{- range $.Values.mons -}}
{{- if has (toString .name) $members }}
ceph-mon: cluster.config.monInitialMembers
    Remove "{{ .name }}". The monitors of the chart must not be in the list, or they
    could start a second cluster with the same ID.
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate the data directory */}}
{{- define "ceph-mon.validateValues.persistence" -}}
{{- if not (regexMatch "^/.*[^/]$" (toString .Values.persistence.hostPath)) }}
ceph-mon: persistence.hostPath
    Set an absolute path other than "/", without a "/" at the end.
{{- end -}}
{{- end -}}
