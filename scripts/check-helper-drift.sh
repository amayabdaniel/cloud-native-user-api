#!/usr/bin/env bash
# check-helper-drift.sh — fail if the shared floating-tag guard
# bodies drift between helm/fastapi-app and helm/vllm.
#
# Why this exists: both charts COPY floatingTags + rejectFloatingTag
# instead of depending on a Helm library chart. The copy avoids a
# migration of the already-shipped fastapi-app helpers onto a
# library dependency (rename call sites, Chart.lock, vendored
# charts/ tarball), but pays for it with duplication. Research-radar
# shipped a similar _dsn() duplication without a drift guard and ate
# the eventual divergence; this script is the fence against the same
# outcome here. Run from the repo root in CI and in a pre-commit
# hook. Exits 0 when the shared bodies are byte-identical (modulo
# the chart-name prefix on `include` references inside the body);
# exits 1 with a unified diff when they differ.
#
# The script compares the BODY of each named define, not the define
# header, so `vllm.floatingTags` and `fastapi-app.floatingTags` are
# considered equivalent when their bodies match after stripping the
# chart-local prefix from any `include "<prefix>.<name>"` call.

set -euo pipefail

FASTAPI_HELPERS="helm/fastapi-app/templates/_helpers.tpl"
VLLM_HELPERS="helm/vllm/templates/_helpers.tpl"

# The names whose bodies must match across both charts. Keep this
# list in sync with the defines that are COPIED (not the chart-local
# helpers like name/fullname/labels which are intentionally
# per-chart). rejectFloatingImageRef is NOT in this list because it
# lives only in fastapi-app — vllm has no compound-image field.
SHARED_DEFINES=(floatingTags rejectFloatingTag)

# extract_body <file> <chart-prefix> <define-name>
#   prints the body of `define "<chart-prefix>.<define-name>"` from
#   <file>, with the chart-local prefix stripped from `include`
#   references so two charts' bodies compare equal when logically
#   identical. Exits non-zero if the define is not found.
extract_body() {
    local file="$1" prefix="$2" name="$3"
    awk -v prefix="$prefix" -v name="$name" '
        $0 ~ "{{- define \"" prefix "\\." name "\" -}}" { in_def = 1; next }
        in_def && /^{{- end -}}$/ { in_def = 0; exit }
        in_def { print }
    ' "$file" | sed "s/\"${prefix}\\./\"/g"
}

fail=0
for name in "${SHARED_DEFINES[@]}"; do
    fastapi_body=$(extract_body "$FASTAPI_HELPERS" "fastapi-app" "$name" || true)
    vllm_body=$(extract_body "$VLLM_HELPERS" "vllm" "$name" || true)

    if [ -z "$fastapi_body" ]; then
        echo "ERROR: define '$name' not found in $FASTAPI_HELPERS" >&2
        fail=1
        continue
    fi
    if [ -z "$vllm_body" ]; then
        echo "ERROR: define '$name' not found in $VLLM_HELPERS" >&2
        fail=1
        continue
    fi

    if ! diff -u \
            <(printf '%s\n' "$fastapi_body") \
            <(printf '%s\n' "$vllm_body") \
            >/dev/null; then
        echo "DRIFT in shared define '$name':" >&2
        diff -u \
            --label "$FASTAPI_HELPERS::$name" \
            --label "$VLLM_HELPERS::$name" \
            <(printf '%s\n' "$fastapi_body") \
            <(printf '%s\n' "$vllm_body") >&2 || true
        fail=1
    fi
done

if [ "$fail" -ne 0 ]; then
    echo "" >&2
    echo "Shared helpers in helm/fastapi-app and helm/vllm have drifted." >&2
    echo "Edit both files in the same commit, or migrate to a library chart." >&2
    exit 1
fi

echo "OK: shared helper bodies match across helm/fastapi-app and helm/vllm"
echo "    (checked: ${SHARED_DEFINES[*]})"
