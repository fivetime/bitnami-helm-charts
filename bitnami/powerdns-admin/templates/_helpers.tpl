{{- /*
Copyright Broadcom, Inc. All Rights Reserved.
SPDX-License-Identifier: APACHE-2.0
*/}}

{{/*
Return the proper PowerDNS-Admin image name
*/}}
{{- define "powerdns-admin.image" -}}
{{- include "common.images.image" (dict "imageRoot" .Values.image "global" .Values.global) -}}
{{- end -}}

{{/*
Return the image with the client of the database
*/}}
{{- define "powerdns-admin.databaseClient.image" -}}
{{- include "common.images.image" (dict "imageRoot" (get .Values.databaseClient .Values.database.type).image "global" .Values.global) -}}
{{- end -}}

{{/*
Return the proper Docker Image Registry Secret Names
*/}}
{{- define "powerdns-admin.imagePullSecrets" -}}
{{- include "common.images.renderPullSecrets" (dict "images" (list .Values.image .Values.databaseClient.postgresql.image .Values.databaseClient.mysql.image) "context" $) -}}
{{- end -}}

{{/*
Create the name of the service account to use
*/}}
{{- define "powerdns-admin.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
    {{ default (include "common.names.fullname" .) .Values.serviceAccount.name }}
{{- else -}}
    {{ default "default" .Values.serviceAccount.name }}
{{- end -}}
{{- end -}}

{{/*
Name of the secret for ingress.hostname
*/}}
{{- define "powerdns-admin.ingress.secretName" -}}
{{- printf "%s-tls" (tpl .Values.ingress.hostname . | replace "*." "") -}}
{{- end -}}

{{/*
Reference to a password: in the existing secret, or in the secret of this chart
{{ include "powerdns-admin.secretKeyRef" (dict "existingSecret" .Values.path.existingSecret "existingKey" "key" "key" "key" "context" $) }}
*/}}
{{- define "powerdns-admin.secretKeyRef" -}}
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
Name of the secret with the certificate for SAML
*/}}
{{- define "powerdns-admin.saml.secretName" -}}
{{- if .Values.auth.saml.existingSecret -}}
    {{- tpl .Values.auth.saml.existingSecret . -}}
{{- else -}}
    {{- printf "%s-saml" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
Name of the volume claims
*/}}
{{- define "powerdns-admin.claimName" -}}
{{- if .Values.persistence.existingClaim -}}
    {{- tpl .Values.persistence.existingClaim . -}}
{{- else -}}
    {{- include "common.names.fullname" . -}}
{{- end -}}
{{- end -}}
{{- define "powerdns-admin.backup.claimName" -}}
{{- if .Values.backup.persistence.existingClaim -}}
    {{- tpl .Values.backup.persistence.existingClaim . -}}
{{- else -}}
    {{- printf "%s-backup" (include "common.names.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
Database port
*/}}
{{- define "powerdns-admin.database.port" -}}
{{- .Values.externalDatabase.port | default (ternary 3306 5432 (eq .Values.database.type "mysql")) -}}
{{- end -}}

{{/*
Port of a URL
{{ include "powerdns-admin.urlPort" "http://powerdns-auth:8081" }}
*/}}
{{- define "powerdns-admin.urlPort" -}}
{{- $url := urlParse . -}}
{{- $ports := dict "http" "80" "https" "443" "ldap" "389" "ldaps" "636" -}}
{{- regexFind ":[0-9]+$" $url.host | trimPrefix ":" | default (get $ports $url.scheme) -}}
{{- end -}}

{{/*
Connection to the database. The application encodes the special characters of the password itself
*/}}
{{- define "powerdns-admin.databaseEnv" -}}
- name: DATABASE_DRIVER
  value: {{ .Values.database.type | quote }}
{{- if eq .Values.database.type "sqlite" }}
- name: DATABASE_NAME
  value: /data/powerdns-admin.db
{{- else }}
- name: DATABASE_HOST
  value: {{ tpl .Values.externalDatabase.host . | quote }}
- name: DATABASE_PORT
  value: {{ include "powerdns-admin.database.port" . | quote }}
- name: DATABASE_NAME
  value: {{ .Values.externalDatabase.database | quote }}
- name: DATABASE_USER
  value: {{ .Values.externalDatabase.user | quote }}
- name: DATABASE_PASSWORD
  valueFrom: {{- include "powerdns-admin.secretKeyRef" (dict "existingSecret" .Values.externalDatabase.existingSecret "existingKey" .Values.externalDatabase.existingSecretPasswordKey "key" "database-password" "context" $) | nindent 4 }}
{{- if .Values.externalDatabase.extraParams }}
- name: DATABASE_EXTRA_PARAMS
  value: {{ .Values.externalDatabase.extraParams | quote }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
Environment that the application needs to start
*/}}
{{- define "powerdns-admin.baseEnv" -}}
- name: HOME
  value: /tmp
- name: FLASK_CONF
  value: /opt/powerdns-admin/config/config.py
- name: SECRET_KEY
  valueFrom: {{- include "powerdns-admin.secretKeyRef" (dict "existingSecret" .Values.existingSecret "existingKey" "secret-key" "key" "secret-key" "context" $) | nindent 4 }}
- name: SALT
  valueFrom: {{- include "powerdns-admin.secretKeyRef" (dict "existingSecret" .Values.existingSecret "existingKey" "salt" "key" "salt" "context" $) | nindent 4 }}
- name: PDNS_ADMIN_LOG_LEVEL
  value: {{ .Values.logLevel | upper | quote }}
{{ include "powerdns-admin.databaseEnv" . }}
{{- end -}}

{{/*
Environment for the login methods
*/}}
{{- define "powerdns-admin.authEnv" -}}
- name: LOCAL_DB_ENABLED
  value: {{ .Values.auth.local.enabled | quote }}
- name: SIGNUP_ENABLED
  value: {{ .Values.auth.local.signupEnabled | quote }}
- name: OTP_FIELD_ENABLED
  value: {{ .Values.auth.twoFactor.enabled | quote }}
- name: OTP_FORCE
  value: {{ .Values.auth.twoFactor.force | quote }}
{{- with .Values.auth.ldap }}
{{- if .enabled }}
- name: LDAP_ENABLED
  value: "true"
- name: LDAP_TYPE
  value: {{ .type | quote }}
- name: LDAP_URI
  value: {{ .uri | quote }}
- name: LDAP_BASE_DN
  value: {{ .baseDn | quote }}
- name: LDAP_ADMIN_USERNAME
  value: {{ .adminUser | quote }}
{{- if or .adminPassword .existingSecret }}
- name: LDAP_ADMIN_PASSWORD
  valueFrom: {{- include "powerdns-admin.secretKeyRef" (dict "existingSecret" .existingSecret "existingKey" .existingSecretPasswordKey "key" "ldap-admin-password" "context" $) | nindent 4 }}
{{- end }}
- name: LDAP_DOMAIN
  value: {{ .domain | quote }}
- name: LDAP_FILTER_BASIC
  value: {{ .filterBasic | quote }}
- name: LDAP_FILTER_USERNAME
  value: {{ .filterUsername | quote }}
- name: LDAP_FILTER_GROUP
  value: {{ .filterGroup | quote }}
- name: LDAP_FILTER_GROUPNAME
  value: {{ .filterGroupname | quote }}
- name: LDAP_SG_ENABLED
  value: {{ .groupsEnabled | quote }}
- name: LDAP_ADMIN_GROUP
  value: {{ .adminGroup | quote }}
- name: LDAP_OPERATOR_GROUP
  value: {{ .operatorGroup | quote }}
- name: LDAP_USER_GROUP
  value: {{ .userGroup | quote }}
{{- end }}
{{- end }}
{{- with .Values.auth.oidc }}
{{- if .enabled }}
- name: OIDC_OAUTH_ENABLED
  value: "true"
- name: OIDC_OAUTH_KEY
  value: {{ .clientId | quote }}
- name: OIDC_OAUTH_SECRET
  valueFrom: {{- include "powerdns-admin.secretKeyRef" (dict "existingSecret" .existingSecret "existingKey" .existingSecretKey "key" "oidc-client-secret" "context" $) | nindent 4 }}
- name: OIDC_OAUTH_SCOPE
  value: {{ .scope | quote }}
- name: OIDC_OAUTH_AUTO_CONFIGURE
  value: {{ not (empty .metadataUrl) | quote }}
- name: OIDC_OAUTH_METADATA_URL
  value: {{ .metadataUrl | quote }}
- name: OIDC_OAUTH_API_URL
  value: {{ .apiUrl | quote }}
- name: OIDC_OAUTH_AUTHORIZE_URL
  value: {{ .authorizeUrl | quote }}
- name: OIDC_OAUTH_TOKEN_URL
  value: {{ .tokenUrl | quote }}
- name: OIDC_OAUTH_LOGOUT_URL
  value: {{ .logoutUrl | quote }}
- name: OIDC_OAUTH_USERNAME
  value: {{ .usernameClaim | quote }}
- name: OIDC_OAUTH_EMAIL
  value: {{ .emailClaim | quote }}
- name: OIDC_OAUTH_FIRSTNAME
  value: {{ .firstNameClaim | quote }}
- name: OIDC_OAUTH_LAST_NAME
  value: {{ .lastNameClaim | quote }}
- name: OIDC_OAUTH_ACCOUNT_NAME_PROPERTY
  value: {{ .accountNameClaim | quote }}
- name: OIDC_OAUTH_ACCOUNT_DESCRIPTION_PROPERTY
  value: {{ .accountDescriptionClaim | quote }}
{{- end }}
{{- end }}
{{- with .Values.auth.google }}
{{- if .enabled }}
- name: GOOGLE_OAUTH_ENABLED
  value: "true"
- name: GOOGLE_OAUTH_CLIENT_ID
  value: {{ .clientId | quote }}
- name: GOOGLE_OAUTH_CLIENT_SECRET
  valueFrom: {{- include "powerdns-admin.secretKeyRef" (dict "existingSecret" .existingSecret "existingKey" .existingSecretKey "key" "google-client-secret" "context" $) | nindent 4 }}
- name: GOOGLE_OAUTH_SCOPE
  value: {{ .scope | quote }}
{{- end }}
{{- end }}
{{- with .Values.auth.github }}
{{- if .enabled }}
- name: GITHUB_OAUTH_ENABLED
  value: "true"
- name: GITHUB_OAUTH_KEY
  value: {{ .clientId | quote }}
- name: GITHUB_OAUTH_SECRET
  valueFrom: {{- include "powerdns-admin.secretKeyRef" (dict "existingSecret" .existingSecret "existingKey" .existingSecretKey "key" "github-client-secret" "context" $) | nindent 4 }}
- name: GITHUB_OAUTH_SCOPE
  value: {{ .scope | quote }}
{{- end }}
{{- end }}
{{- with .Values.auth.azure }}
{{- if .enabled }}
- name: AZURE_OAUTH_ENABLED
  value: "true"
- name: AZURE_OAUTH_KEY
  value: {{ .clientId | quote }}
- name: AZURE_OAUTH_SECRET
  valueFrom: {{- include "powerdns-admin.secretKeyRef" (dict "existingSecret" .existingSecret "existingKey" .existingSecretKey "key" "azure-client-secret" "context" $) | nindent 4 }}
- name: AZURE_OAUTH_SCOPE
  value: {{ .scope | quote }}
- name: AZURE_OAUTH_AUTO_CONFIGURE
  value: "true"
- name: AZURE_OAUTH_METADATA_URL
  value: {{ printf "https://login.microsoftonline.com/%s/v2.0/.well-known/openid-configuration" .tenantId | quote }}
{{- end }}
{{- end }}
{{- with .Values.auth.saml }}
{{- if .enabled }}
- name: SAML_ENABLED
  value: "true"
- name: SAML_DEBUG
  value: {{ .debug | quote }}
- name: SAML_METADATA_URL
  value: {{ .metadataUrl | quote }}
- name: SAML_METADATA_CACHE_LIFETIME
  value: {{ .metadataCacheLifetime | quote }}
{{- if .idpEntityId }}
- name: SAML_IDP_ENTITY_ID
  value: {{ .idpEntityId | quote }}
{{- end }}
- name: SAML_IDP_SSO_BINDING
  value: {{ .idpSsoBinding | quote }}
{{- if .nameidFormat }}
- name: SAML_NAMEID_FORMAT
  value: {{ .nameidFormat | quote }}
{{- end }}
- name: SAML_SP_ENTITY_ID
  value: {{ .spEntityId | quote }}
- name: SAML_SP_CONTACT_NAME
  value: {{ .spContactName | quote }}
- name: SAML_SP_CONTACT_MAIL
  value: {{ .spContactMail | quote }}
- name: SAML_CERT
  value: /opt/powerdns-admin/saml/tls.crt
- name: SAML_KEY
  value: /opt/powerdns-admin/saml/tls.key
- name: SAML_SIGN_REQUEST
  value: {{ .signRequest | quote }}
- name: SAML_WANT_MESSAGE_SIGNED
  value: {{ .wantMessageSigned | quote }}
- name: SAML_ASSERTION_ENCRYPTED
  value: {{ .assertionEncrypted | quote }}
- name: SAML_LOGOUT
  value: {{ .logout | quote }}
{{- if .logoutUrl }}
- name: SAML_LOGOUT_URL
  value: {{ .logoutUrl | quote }}
{{- end }}
{{- range $name, $attribute := .attributes }}
{{- if $attribute }}
- name: {{ printf "SAML_ATTRIBUTE_%s" (upper $name) }}
  value: {{ $attribute | quote }}
{{- end }}
{{- end }}
{{- if .adminGroup }}
- name: SAML_GROUP_ADMIN_NAME
  value: {{ .adminGroup | quote }}
{{- end }}
{{- if .operatorGroup }}
- name: SAML_GROUP_OPERATOR_NAME
  value: {{ .operatorGroup | quote }}
{{- end }}
{{- if .groupToAccountMapping }}
- name: SAML_GROUP_TO_ACCOUNT_MAPPING
  value: {{ .groupToAccountMapping | quote }}
{{- end }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
Volume mounts that the application needs to start
*/}}
{{- define "powerdns-admin.baseVolumeMounts" -}}
- name: empty-dir
  mountPath: /tmp
  subPath: tmp-dir
- name: config
  mountPath: /opt/powerdns-admin/config
  readOnly: true
{{- if .Values.auth.saml.enabled }}
- name: saml
  mountPath: /opt/powerdns-admin/saml
  readOnly: true
{{- end }}
{{- end -}}

{{/*
Compile all warnings into a single message, and call fail.
*/}}
{{- define "powerdns-admin.validateValues" -}}
{{- $messages := list -}}
{{- $messages := append $messages (include "powerdns-admin.validateValues.application" .) -}}
{{- $messages := append $messages (include "powerdns-admin.validateValues.auth" .) -}}
{{- $messages := append $messages (include "powerdns-admin.validateValues.database" .) -}}
{{- $messages := append $messages (include "powerdns-admin.validateValues.deployment" .) -}}
{{- $messages := without $messages "" -}}
{{- $message := join "\n" $messages -}}

{{- if $message -}}
{{-   printf "\nVALUES VALIDATION:\n%s" $message | fail -}}
{{- end -}}
{{- end -}}

{{/* Validate values of PowerDNS-Admin - Application */}}
{{- define "powerdns-admin.validateValues.application" -}}
{{- if and (not .Values.existingSecret) .Values.secretKey (lt (len .Values.secretKey) 32) }}
powerdns-admin: secretKey
    The key needs at least 32 characters.
{{- end -}}
{{- if and (not .Values.existingSecret) .Values.salt (not (regexMatch "^\\$2[aby]\\$[0-9]{2}\\$[./A-Za-z0-9]{22}$" .Values.salt)) }}
powerdns-admin: salt
    The salt must be a bcrypt salt with 29 characters, e.g. the output of bcrypt.gensalt().
{{- end -}}
{{- if not (has .Values.logLevel (list "debug" "info" "warning" "error" "critical")) }}
powerdns-admin: logLevel
    Allowed values are debug, info, warning, error and critical.
{{- end -}}
{{- if and .Values.scriptName (not (regexMatch "^(/[^/]+)+$" .Values.scriptName)) }}
powerdns-admin: scriptName
    The path must start with a slash and must not end with one, e.g. /powerdns.
{{- end -}}
{{- if and .Values.powerdnsApi.url (not (regexMatch "^https?://" .Values.powerdnsApi.url)) }}
powerdns-admin: powerdnsApi.url
    The URL must start with http:// or https://.
{{- end -}}
{{- if and .Values.powerdnsApi.url (not .Values.powerdnsApi.key) (not .Values.powerdnsApi.existingSecret) }}
powerdns-admin: powerdnsApi.key
    Set powerdnsApi.key or powerdnsApi.existingSecret too.
{{- end -}}
{{- if and .Values.mail.enabled (or (not .Values.mail.host) (not .Values.mail.sender)) }}
powerdns-admin: mail.host, mail.sender
    Both are required to send mails.
{{- end -}}
{{- if and .Values.mail.enabled .Values.mail.useTls .Values.mail.useSsl }}
powerdns-admin: mail.useTls, mail.useSsl
    Only one of them can be used.
{{- end -}}
{{- end -}}

{{/* Validate values of PowerDNS-Admin - Login methods */}}
{{- define "powerdns-admin.validateValues.auth" -}}
{{- with .Values.auth.ldap -}}
{{- if .enabled -}}
{{- if not (has .type (list "ldap" "ad")) }}
powerdns-admin: auth.ldap.type
    Allowed values are ldap and ad.
{{- end -}}
{{- if or (not .uri) (not .baseDn) }}
powerdns-admin: auth.ldap.uri, auth.ldap.baseDn
    Both are required for LDAP.
{{- end -}}
{{- if and (eq .type "ad") (not .domain) }}
powerdns-admin: auth.ldap.domain
    The domain is required for Active Directory.
{{- end -}}
{{- if contains "=" .filterUsername }}
powerdns-admin: auth.ldap.filterUsername
    This is the name of an attribute, e.g. uid, not a filter.
{{- end -}}
{{- if and .groupsEnabled (not .adminGroup) (not .operatorGroup) (not .userGroup) }}
powerdns-admin: auth.ldap.groupsEnabled
    Set at least one of adminGroup, operatorGroup and userGroup. Nobody could log in otherwise.
{{- end -}}
{{- end -}}
{{- end -}}
{{- range $name := list "oidc" "google" "github" "azure" -}}
{{- with get $.Values.auth $name -}}
{{- if and .enabled (or (not .clientId) (not (or .clientSecret .existingSecret))) }}
powerdns-admin: auth.{{ $name }}
    clientId and either clientSecret or existingSecret are required.
{{- end -}}
{{- end -}}
{{- end -}}
{{- with .Values.auth.oidc -}}
{{- if and .enabled (not .metadataUrl) (or (not .authorizeUrl) (not .tokenUrl) (not .apiUrl)) }}
powerdns-admin: auth.oidc.metadataUrl
    Set either metadataUrl, or authorizeUrl, tokenUrl and apiUrl.
{{- end -}}
{{- end -}}
{{- if and .Values.auth.azure.enabled (not .Values.auth.azure.tenantId) }}
powerdns-admin: auth.azure.tenantId
    The tenant ID is required.
{{- end -}}
{{- with .Values.auth.saml -}}
{{- if .enabled -}}
{{- if or (not .metadataUrl) (not .spEntityId) }}
powerdns-admin: auth.saml.metadataUrl, auth.saml.spEntityId
    Both are required for SAML.
{{- end -}}
{{- if or (not .spContactName) (not .spContactMail) }}
powerdns-admin: auth.saml.spContactName, auth.saml.spContactMail
    Both are required for SAML. The application fails without a contact person.
{{- end -}}
{{- if not (or .existingSecret (and .cert .key)) }}
powerdns-admin: auth.saml.cert, auth.saml.key
    Set both of them, or auth.saml.existingSecret.
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* Validate values of PowerDNS-Admin - Database */}}
{{- define "powerdns-admin.validateValues.database" -}}
{{- if not (has .Values.database.type (list "postgresql" "mysql" "sqlite")) }}
powerdns-admin: database.type
    Allowed values are postgresql, mysql and sqlite.
{{- else if eq .Values.database.type "sqlite" -}}
{{- if or (gt (int .Values.replicaCount) 1) .Values.autoscaling.hpa.enabled }}
powerdns-admin: replicaCount, autoscaling.hpa.enabled
    Only one replica can use SQLite. Use PostgreSQL or MySQL for more.
{{- end -}}
{{- if or .Values.dbInit.enabled .Values.backup.enabled }}
powerdns-admin: dbInit.enabled, backup.enabled
    They are not available with SQLite.
{{- end -}}
{{- else -}}
{{- if not .Values.externalDatabase.host }}
powerdns-admin: externalDatabase.host
    A database server is required. Set database.type=sqlite to test the application without one.
{{- end -}}
{{- if not (or .Values.externalDatabase.password .Values.externalDatabase.existingSecret) }}
powerdns-admin: externalDatabase.password
    Set externalDatabase.password or externalDatabase.existingSecret.
{{- end -}}
{{- if and .Values.dbInit.enabled (not (or .Values.dbInit.adminPassword .Values.dbInit.existingSecret)) }}
powerdns-admin: dbInit.adminPassword
    Set dbInit.adminPassword or dbInit.existingSecret.
{{- end -}}
{{- end -}}
{{- if and .Values.backup.enabled (lt (int .Values.backup.retention) 1) }}
powerdns-admin: backup.retention
    At least one backup must be kept.
{{- end -}}
{{- end -}}

{{/* Validate values of PowerDNS-Admin - Deployment */}}
{{- define "powerdns-admin.validateValues.deployment" -}}
{{- if and .Values.pdb.create .Values.pdb.minAvailable .Values.pdb.maxUnavailable }}
powerdns-admin: pdb
    Set either pdb.minAvailable or pdb.maxUnavailable.
{{- end -}}
{{- if and .Values.ingress.enabled .Values.ingress.tls (not .Values.ingress.hostname) }}
powerdns-admin: ingress.hostname
    The hostname is required for ingress.tls.
{{- end -}}
{{- end -}}
