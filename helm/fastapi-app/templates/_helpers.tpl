{{- define "fastapi-app.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "fastapi-app.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{- define "fastapi-app.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{ include "fastapi-app.selectorLabels" . }}
app.kubernetes.io/version: {{ .Values.image.tag | default .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "fastapi-app.selectorLabels" -}}
app.kubernetes.io/name: {{ include "fastapi-app.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "fastapi-app.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "fastapi-app.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{- /*
  Single source of truth for the chart's floating-tag reject list.
  Any helper that checks a tag against this list MUST read it from
  here — a second copy is a drift surface, and this chart already
  taught the fleet what a message drifting from its predicate costs
  (see 0797a45 and feedback_guard_message_is_a_measurement). Emitted
  as space-separated so consumers rebuild the list via
  `splitList " " (include "fastapi-app.floatingTags" .)`.
*/ -}}
{{- define "fastapi-app.floatingTags" -}}
latest stable edge nightly main master
{{- end -}}

{{- /*
  rejectFloatingTag: fails if an ALREADY-SPLIT tag string is a known
  floating alias. Caller passes a dict with `tag` (the tag value),
  `key` (the values.yaml path the operator must correct), and `hint`
  (an example immutable --set invocation). Used by image.tag where
  the tag is already a separate value.
*/ -}}
{{- define "fastapi-app.rejectFloatingTag" -}}
{{- $floating := splitList " " (include "fastapi-app.floatingTags" .) -}}
{{- if has .tag $floating -}}
{{- fail (printf "%s=%q is a floating tag — pin an immutable tag (e.g. %s); floating tags defeat image signing and reproducible incident forensics" .key .tag .hint) -}}
{{- end -}}
{{- end -}}

{{- /*
  rejectFloatingImageRef: fails if a COMPOUND image reference (one
  opaque `[registry[:port]/]name:tag` or `name@sha256:digest` string)
  carries a floating tag. Shape differs from image.tag because the
  tag isn't pre-split. Caller passes `img`, `key`, `hint`.

    - @sha256:... : digest-pinned, immutable by construction, pass.
    - no `:` at all : no explicit tag, Kubernetes resolves to :latest
      implicitly on pull — reject with a message naming the shape.
    - otherwise : take the LAST `:`-segment as the tag (last-colon
      split, not first — a registry with a port like
      `registry:5000/postgres:17.2` would break a first-colon split
      but resolves correctly to `17.2` under last-colon), and run
      it through the shared reject list.
*/ -}}
{{- define "fastapi-app.rejectFloatingImageRef" -}}
{{- $img := .img -}}
{{- $key := .key -}}
{{- $hint := .hint -}}
{{- if contains "@" $img -}}
{{- /* digest-pinned, immutable; accept */ -}}
{{- else if not (contains ":" $img) -}}
{{- fail (printf "%s=%q has no explicit tag — pin an immutable tag (e.g. %s) or a digest; an unqualified image resolves to :latest implicitly and floats on every pod restart" $key $img $hint) -}}
{{- else -}}
{{- $tag := last (splitList ":" $img) -}}
{{- $floating := splitList " " (include "fastapi-app.floatingTags" .) -}}
{{- if has $tag $floating -}}
{{- fail (printf "%s=%q has floating tag %q — pin an immutable tag (e.g. %s) or a digest; floating tags defeat image signing and reproducible incident forensics" $key $img $tag $hint) -}}
{{- end -}}
{{- end -}}
{{- end -}}
