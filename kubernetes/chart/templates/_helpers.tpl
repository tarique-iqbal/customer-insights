{{/* Name of the Secret that holds the database credentials. */}}
{{- define "csat.dbSecretName" -}}
{{- default "csat-db" .Values.mysql.existingSecret -}}
{{- end -}}

{{/*
Container securityContext that meets the "restricted" Pod Security Standard,
plus a read-only root filesystem. Pass the uid to run as (also used as the
gid), e.g. include "csat.restrictedSecurityContext" 33. Anything the process
writes needs its own emptyDir mount.
*/}}
{{- define "csat.restrictedSecurityContext" -}}
runAsNonRoot: true
runAsUser: {{ . }}
runAsGroup: {{ . }}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop: ["ALL"]
{{- end -}}
