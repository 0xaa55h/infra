{{/*
Middleware name, per release so several apps can share a namespace without fighting over one object.
Named templates are global, so the parent chart calls these with its own context (same .Release).
*/}}
{{- define "authentik-forward-auth.name" -}}
{{- printf "%s-authentik" .Release.Name | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/* HTTPRoute rule `filters` list entry attaching the middleware. */}}
{{- define "authentik-forward-auth.filters" -}}
- type: ExtensionRef
  extensionRef:
    group: traefik.io
    kind: Middleware
    name: {{ include "authentik-forward-auth.name" . }}
{{- end }}
