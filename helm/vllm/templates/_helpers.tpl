{{- define "vllm.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "vllm.fullname" -}}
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

{{- define "vllm.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{ include "vllm.selectorLabels" . }}
app.kubernetes.io/version: {{ .Values.image.tag | default .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "vllm.selectorLabels" -}}
app.kubernetes.io/name: {{ include "vllm.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- /*
  floatingTags / rejectFloatingTag: COPIED from
  helm/fastapi-app/templates/_helpers.tpl (see f922cad, 5a098fe and
  feedback_guard_message_is_a_measurement). Copy over library-chart
  because migrating the already-shipped fastapi-app helpers onto a
  library dependency means renaming every call site in the chart that
  works today, re-running helm dep build, and committing a Chart.lock
  + a vendored charts/ tarball — a drift surface replaced, not
  removed. The duplication risk the _dsn() case shipped on is handled
  by scripts/check-helper-drift.sh, which diffs the two blocks and
  fails when they differ — invoked by `make helm-drift`, which is the
  half that was missing until 2026-12-17: the script existed, said in
  its own header that it ran in CI and in a pre-commit hook, and this
  repo had neither. If this define's body is edited, the same edit
  must land in helm/fastapi-app/templates/_helpers.tpl in the same
  commit, or the drift check will reject it. rejectFloatingImageRef
  lives only in fastapi-app because schemaJob.image is the only
  compound-string image field in the repo; vllm's image is split
  (repository + tag) so only the tag-level guard is needed here.
*/ -}}
{{- define "vllm.floatingTags" -}}
latest stable edge nightly main master
{{- end -}}

{{- define "vllm.rejectFloatingTag" -}}
{{- $floating := splitList " " (include "vllm.floatingTags" .) -}}
{{- if has (lower .tag) $floating -}}
{{- fail (printf "%s=%q is a floating tag (case-insensitive match against latest/stable/edge/nightly/main/master) — pin an immutable tag (e.g. %s); floating tags defeat image signing and reproducible incident forensics" .key .tag .hint) -}}
{{- end -}}
{{- end -}}
