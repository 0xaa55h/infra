{{/* Policy rules for one rbac group/user entry. */}}
{{- define "cluster-rbac.rules" -}}
{{- $resources := without (.kinds | default list) "" -}}
- apiGroups: {{ .apiGroups | default (list "*") | toJson }}
  resources: {{ $resources | default (list "*") | toJson }}
  verbs: {{ .actions | toJson }}
{{- end }}

{{- define "cluster-rbac.labels" -}}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: cluster-rbac
{{- end }}
