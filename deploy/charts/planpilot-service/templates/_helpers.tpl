{{/* Resource name: the release name (auth, todo, agent, web). */}}
{{- define "svc.name" -}}
{{ .Release.Name }}
{{- end }}

{{/* Image tag: image.tag, else the chart's appVersion. */}}
{{- define "svc.tag" -}}
{{ .Values.image.tag | default .Chart.AppVersion }}
{{- end }}

{{- define "svc.image" -}}
{{- with .Values.image.registry }}{{ . }}/{{ end -}}
{{ .Values.image.name | default .Release.Name }}:{{ include "svc.tag" . }}
{{- end }}

{{/* Selector labels - never change (immutable) */}}
{{- define "svc.selectorLabels" -}}
app: {{ include "svc.name" . }}
{{- end }}

{{- define "svc.labels" -}}
{{ include "svc.selectorLabels" . }}
app.kubernetes.io/name: {{ include "svc.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ include "svc.tag" . | quote }}
app.kubernetes.io/part-of: planpilot
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end }}
