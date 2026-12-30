{{- /*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/*
Return the proper kubetron image name
*/}}
{{- define "kubetron.image" -}}
{{- include "common.images.image" (dict "imageRoot" .Values.image "global" .Values.global) -}}
{{- end -}}

{{/*
Return the proper Docker Image Registry Secret Names
*/}}
{{- define "kubetron.imagePullSecrets" -}}
{{- include "common.images.renderPullSecrets" (dict "images" (list .Values.image) "context" $) -}}
{{- end -}}

{{/*
Fullname of the release that owns the objects that exist once per cluster
*/}}
{{- define "kubetron.controlPlaneName" -}}
{{- if .Values.sharedResources.create -}}
{{- include "common.names.fullname" . -}}
{{- else -}}
{{- tpl .Values.controlPlaneName . -}}
{{- end -}}
{{- end -}}

{{/*
Label of the pods of all the releases that share the control plane
*/}}
{{- define "kubetron.controlPlaneLabel" -}}
kubetron.network.kubevirt.io/control-plane: {{ include "kubetron.controlPlaneName" . | quote }}
{{- end -}}

{{/*
Create the name of the service account to use
*/}}
{{- define "kubetron.serviceAccountName" -}}
{{- if not .Values.sharedResources.create -}}
    {{ default (include "kubetron.controlPlaneName" .) .Values.serviceAccount.name }}
{{- else if .Values.serviceAccount.create -}}
    {{ default (include "common.names.fullname" .) .Values.serviceAccount.name }}
{{- else -}}
    {{ default "default" .Values.serviceAccount.name }}
{{- end -}}
{{- end -}}

{{/*
Name of the Secret holding the webhook serving certificate
*/}}
{{- define "kubetron.webhook.secretName" -}}
{{- if .Values.webhook.certificate.existingSecret -}}
{{- tpl .Values.webhook.certificate.existingSecret . -}}
{{- else -}}
{{- printf "%s-webhook-tls" (include "kubetron.controlPlaneName" . | trunc 51 | trimSuffix "-") -}}
{{- end -}}
{{- end -}}

{{/*
Whether cert-manager issues the certificate
*/}}
{{- define "kubetron.webhook.useCertManager" -}}
{{- if and (not .Values.webhook.certificate.existingSecret) .Values.webhook.certificate.certManager.enabled -}}
true
{{- end -}}
{{- end -}}

{{/*
Whether Helm generates the certificate
*/}}
{{- define "kubetron.webhook.autoGenerate" -}}
{{- if and (not .Values.webhook.certificate.existingSecret) (not .Values.webhook.certificate.certManager.enabled) -}}
true
{{- end -}}
{{- end -}}

{{/*
CA, Base64 encoded, of the certificate in the existing Secret. Empty when there is none
*/}}
{{- define "kubetron.webhook.existingCABundle" -}}
{{- if .Values.webhook.certificate.caBundle -}}
{{- .Values.webhook.certificate.caBundle | b64enc -}}
{{- else -}}
{{- $secret := lookup "v1" "Secret" (include "common.names.namespace" .) (include "kubetron.webhook.secretName" .) -}}
{{- if and $secret $secret.data -}}
{{- index $secret.data "ca.crt" | default "" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Pod anti-affinity of the preset. Only pods of the same revision count: otherwise the pods that an update is about to
delete can push the new ones onto the same node
*/}}
{{- define "kubetron.podAntiAffinity" -}}
{{- $podLabels := include "common.tplvalues.merge" ( dict "values" ( list .Values.podLabels .Values.commonLabels ) "context" . ) -}}
{{- $antiAffinity := include "common.affinities.pods" (dict "type" .Values.podAntiAffinityPreset "component" "manager" "customLabels" $podLabels "context" $) | fromYaml -}}
{{- if semverCompare ">=1.29-0" (include "common.capabilities.kubeVersion" .) -}}
{{- range $antiAffinity.preferredDuringSchedulingIgnoredDuringExecution -}}
{{- $_ := set .podAffinityTerm "matchLabelKeys" (list "pod-template-hash") -}}
{{- end -}}
{{- end -}}
{{- if $antiAffinity -}}
{{- toYaml $antiAffinity -}}
{{- end -}}
{{- end -}}

{{/*
Arguments for the manager
*/}}
{{- define "kubetron.args" -}}
- -shard={{ .Values.controller.shard }}
{{- if .Values.controller.leaderElect }}
- -leader-elect
{{- end }}
{{- if .Values.controller.clusterID }}
- -cluster-id={{ .Values.controller.clusterID }}
{{- end }}
{{- if .Values.controller.region }}
- -region={{ .Values.controller.region }}
{{- end }}
- -key-prefix={{ .Values.controller.keyPrefix }}
- -privileged-role={{ .Values.controller.privilegedRole }}
{{- if .Values.controller.nodeChassisSuffix }}
- -node-chassis-suffix={{ .Values.controller.nodeChassisSuffix }}
{{- end }}
{{- if .Values.controller.enforceShardPlacement }}
- -enforce-shard-placement
{{- end }}
- -dns-zone={{ .Values.controller.dnsZone }}
{{- if .Values.controller.defaultDNSNameservers }}
- -default-dns-nameservers={{ join "," .Values.controller.defaultDNSNameservers }}
{{- end }}
- -probe-helper-image={{ default (include "kubetron.image" .) (tpl .Values.controller.probeHelperImage .) }}
- -gc-interval={{ .Values.controller.gcInterval }}
- -claim-concurrency={{ int .Values.controller.claimConcurrency }}
- -binding-concurrency={{ int .Values.controller.bindingConcurrency }}
- -pool-concurrency={{ int .Values.controller.poolConcurrency }}
- -cache-sync-timeout={{ .Values.controller.cacheSyncTimeout }}
- -kubezoo-profile-namespace={{ .Values.kubezoo.profileNamespace }}
{{- if .Values.kubezoo.profileSecretsOnly }}
- -profile-secrets-only
{{- end }}
- -kubezoo-pool-size={{ int .Values.kubezoo.pool.size }}
- -kubezoo-pool-min-available={{ int .Values.kubezoo.pool.minAvailable }}
{{- if .Values.kubezoo.networkPolicy.enabled }}
- -kubezoo-networkpolicy
{{- end }}
- -webhook-port={{ .Values.containerPorts.webhook }}
- -health-probe-bind-address=:{{ .Values.containerPorts.health }}
{{- if .Values.metrics.enabled }}
- -metrics-bind-address=:{{ .Values.containerPorts.metrics }}
{{- else }}
- -metrics-bind-address=0
{{- end }}
- -zap-devel=false
- -zap-log-level={{ .Values.controller.logLevel }}
{{- if .Values.controller.extraArgs }}
{{ include "common.tplvalues.render" (dict "value" .Values.controller.extraArgs "context" $) }}
{{- end }}
{{- end -}}

{{/*
Compile all warnings into a single message.
*/}}
{{- define "kubetron.validateValues" -}}
{{- $messages := list -}}
{{- $messages = append $messages (include "kubetron.validateValues.controlPlane" .) -}}
{{- $messages = append $messages (include "kubetron.validateValues.replicas" .) -}}
{{- $messages = append $messages (include "kubetron.validateValues.controller" .) -}}
{{- $messages = append $messages (include "kubetron.validateValues.kubezoo" .) -}}
{{- $messages = append $messages (include "kubetron.validateValues.certificate" .) -}}
{{- $messages = append $messages (include "kubetron.validateValues.failurePolicy" .) -}}
{{- $messages = without $messages "" -}}
{{- $message := join "\n" $messages -}}
{{- if $message -}}
{{-   printf "\nVALUES VALIDATION:\n%s" $message | fail -}}
{{- end -}}
{{- end -}}

{{- define "kubetron.validateValues.controlPlane" -}}
{{- if and (not .Values.sharedResources.create) (not .Values.controlPlaneName) -}}
kubetron: controlPlaneName
    sharedResources.create is false, so controlPlaneName must be the fullname of the release
    that creates the shared resources.
{{- else if and .Values.sharedResources.create .Values.controlPlaneName (ne (tpl .Values.controlPlaneName .) (include "common.names.fullname" .)) -}}
kubetron: controlPlaneName
    controlPlaneName is {{ .Values.controlPlaneName | quote }}, the name of another release, but this one creates the
    shared resources itself. Set sharedResources.create=false or leave controlPlaneName empty.
{{- end -}}
{{- end -}}

{{- define "kubetron.validateValues.replicas" -}}
{{- $replicas := int .Values.replicaCount -}}
{{- if .Values.autoscaling.enabled -}}
{{- $replicas = int .Values.autoscaling.maxReplicas -}}
{{- end -}}
{{- if and (gt $replicas 1) (not .Values.controller.leaderElect) -}}
kubetron: controller.leaderElect
    There can be {{ $replicas }} replicas but controller.leaderElect is false. Two managers that
    reconcile the same claims race each other.
{{- end -}}
{{- end -}}

{{- define "kubetron.validateValues.controller" -}}
{{- $label := "^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$" -}}
{{- $errors := list -}}
{{- $c := .Values.controller -}}
{{- $domain := trimSuffix "/" $c.keyPrefix -}}
{{- if or (not (hasSuffix "/" $c.keyPrefix)) (gt (len $domain) 253) (not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?(\\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)*$" $domain)) -}}
{{- $errors = append $errors (printf "kubetron: controller.keyPrefix\n    Must be a DNS subdomain followed by one slash, got %q." $c.keyPrefix) -}}
{{- else if regexMatch "(^|\\.)(kubernetes|k8s)\\.io$" $domain -}}
{{- $errors = append $errors (printf "kubetron: controller.keyPrefix\n    %q is in a domain that is reserved for Kubernetes." $c.keyPrefix) -}}
{{- end -}}
{{- if not (regexMatch $label (toString $c.shard)) -}}
{{- $errors = append $errors (printf "kubetron: controller.shard\n    Must be a DNS label (lowercase letters, digits and '-'), got %q." (toString $c.shard)) -}}
{{- end -}}
{{- if and $c.clusterID (not (regexMatch $label (toString $c.clusterID))) -}}
{{- $errors = append $errors (printf "kubetron: controller.clusterID\n    Must be a DNS label (lowercase letters, digits and '-'), got %q." (toString $c.clusterID)) -}}
{{- end -}}
{{- if not (has $c.privilegedRole (list "admin" "service")) -}}
{{- $errors = append $errors (printf "kubetron: controller.privilegedRole\n    Must be admin or service, got %q." $c.privilegedRole) -}}
{{- end -}}
{{- if not (has $c.logLevel (list "debug" "info" "error")) -}}
{{- $errors = append $errors (printf "kubetron: controller.logLevel\n    Must be debug, info or error, got %q." $c.logLevel) -}}
{{- end -}}
{{- join "\n" $errors -}}
{{- end -}}

{{- define "kubetron.validateValues.kubezoo" -}}
{{- if and (not .Values.kubezoo.profileNamespace) (or .Values.kubezoo.profileSecretsOnly .Values.kubezoo.podWebhook.enabled .Values.kubezoo.networkPolicy.enabled) -}}
kubetron: kubezoo.profileNamespace
    The kubezoo features need the namespace with the profiles of the tenants.
{{- end -}}
{{- end -}}

{{- define "kubetron.validateValues.certificate" -}}
{{- if and .Values.webhook.certificate.existingSecret .Values.webhook.certificate.certManager.enabled -}}
kubetron: webhook.certificate
    Both webhook.certificate.existingSecret and webhook.certificate.certManager.enabled are set.
    Pick one: the Secret you already have, or let cert-manager issue one.
{{- else if and .Values.sharedResources.create .Values.webhook.certificate.existingSecret (not (include "kubetron.webhook.existingCABundle" .)) -}}
kubetron: webhook.certificate.existingSecret
    No CA for the API server to trust: Secret {{ include "kubetron.webhook.secretName" . }} does not exist in
    namespace {{ include "common.names.namespace" . }}, has no ca.crt, or cannot be read while rendering.
    Without it every webhook call fails. Fix the Secret or set webhook.certificate.caBundle.
{{- end -}}
{{- end -}}

{{- define "kubetron.validateValues.failurePolicy" -}}
{{- if not (has .Values.webhook.failurePolicy (list "Fail" "Ignore")) -}}
kubetron: webhook.failurePolicy
    Must be Fail or Ignore, got {{ .Values.webhook.failurePolicy | quote }}.
{{- end -}}
{{- end -}}
