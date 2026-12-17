#!/usr/bin/env bash
# check-helm-guards.sh — render every chart under helm/ against a
# matrix of image values and assert each one is accepted or refused
# for the RIGHT reason.
#
# Why this exists: four commits (e8650da, 0797a45, f922cad, 5a098fe,
# f90a75e) built `fail` guards into helm/fastapi-app and helm/vllm
# that reject floating image tags, and until this script landed
# NOTHING in the repo rendered a chart. There is no CI workflow here,
# no Makefile target existed, and .git/hooks held only the stock
# samples — so the guards were correct and unreachable, which is the
# same shape as the twelve unreachable terraform tests in gpu-lab
# (ea1c012). A `fail` nobody renders defends nothing.
#
# Two properties this asserts that an exit code alone cannot:
#
#   1. A REJECT must carry the expected message. `postgres:` used to
#      fail the render — at the YAML parser, with "mapping values are
#      not allowed in this context". rc=1 for an unrelated reason
#      reads as a pass to any check that only looks at the status.
#      Every reject case therefore pins a substring of the message.
#
#   2. Every chart under helm/ must appear in the matrix. The case
#      list is DISCOVERY; helm/*/Chart.yaml is what is PROTECTED. A
#      third chart added later would otherwise be covered by nothing
#      and this script would still print OK.
#
# The floating-alias list is read out of the chart's own
# `floatingTags` define rather than restated here — restating it
# would make this file a second edit site for the very list whose
# single-sourcing the helper comment argues for.
#
# Usage: scripts/check-helm-guards.sh   (from the repo root)
# Exit:  0 all cases held / 1 a case failed / 2 a usage or setup error

set -uo pipefail

if ! command -v helm >/dev/null 2>&1; then
    echo "ERROR: helm not on PATH — cannot render charts" >&2
    exit 2
fi
if [ ! -d helm ]; then
    echo "ERROR: run from the repo root (no helm/ directory here)" >&2
    exit 2
fi

FASTAPI=helm/fastapi-app
VLLM=helm/vllm

# A pinned baseline for each chart: every case below starts from
# these and overrides exactly the field under test, so a failure
# names one value and not a combination.
FASTAPI_OK=(--set image.repository=example.dkr.ecr.us-east-1.amazonaws.com/fastapi-app --set image.tag=v0.1.0)
VLLM_OK=(--set image.repository=vllm/vllm-openai --set image.tag=v0.15.1)

pass=0
fail=0
cases=0

# render <chart> <args...> -> sets RENDER_RC and RENDER_ERR
render() {
    local chart="$1"; shift
    RENDER_ERR=$(helm template guardcheck "$chart" "$@" 2>&1 >/dev/null)
    RENDER_RC=$?
}

# expect_accept <label> <chart> <args...>
expect_accept() {
    local label="$1" chart="$2"; shift 2
    cases=$((cases + 1))
    render "$chart" "$@"
    if [ "$RENDER_RC" -eq 0 ]; then
        printf '  ok       accept  %s\n' "$label"
        pass=$((pass + 1))
    else
        printf '  FAIL     accept  %s\n' "$label" >&2
        printf '           rendered rc=%s: %s\n' "$RENDER_RC" "$(printf '%s' "$RENDER_ERR" | head -1)" >&2
        fail=$((fail + 1))
    fi
}

# expect_reject <label> <needle> <chart> <args...>
expect_reject() {
    local label="$1" needle="$2" chart="$3"; shift 3
    cases=$((cases + 1))
    render "$chart" "$@"
    if [ "$RENDER_RC" -eq 0 ]; then
        printf '  FAIL     reject  %s — rendered clean\n' "$label" >&2
        fail=$((fail + 1))
    elif ! printf '%s' "$RENDER_ERR" | grep -qF -- "$needle"; then
        printf '  FAIL     reject  %s — refused for the WRONG reason\n' "$label" >&2
        printf '           wanted substring: %s\n' "$needle" >&2
        printf '           got            : %s\n' "$(printf '%s' "$RENDER_ERR" | head -1)" >&2
        fail=$((fail + 1))
    else
        printf '  ok       reject  %s\n' "$label"
        pass=$((pass + 1))
    fi
}

# ---------------------------------------------------------------
# 0. The alias list, read from the chart instead of restated here.
# ---------------------------------------------------------------
read_floating_tags() {
    local file="$1" prefix="$2"
    awk -v pat="{{- define \"$prefix.floatingTags\" -}}" '
        index($0, pat) == 1 { in_def = 1; next }
        in_def && /^{{- end -}}$/ { exit }
        in_def { print }
    ' "$file"
}

FASTAPI_ALIASES=$(read_floating_tags "$FASTAPI/templates/_helpers.tpl" fastapi-app)
VLLM_ALIASES=$(read_floating_tags "$VLLM/templates/_helpers.tpl" vllm)

if [ -z "$FASTAPI_ALIASES" ] || [ -z "$VLLM_ALIASES" ]; then
    echo "ERROR: could not read the floatingTags define out of one of the charts;" >&2
    echo "       the matrix below would silently check nothing. Did the define move?" >&2
    exit 2
fi
if [ "$FASTAPI_ALIASES" != "$VLLM_ALIASES" ]; then
    echo "ERROR: the two charts' floatingTags lists differ — run scripts/check-helper-drift.sh" >&2
    exit 2
fi

echo "floating aliases read from the charts: $FASTAPI_ALIASES"
echo

# ---------------------------------------------------------------
# 1. image.tag, both charts, every alias the chart itself lists,
#    in three cases each: as-written, upper, and title.
# ---------------------------------------------------------------
echo "image.tag (fastapi-app):"
for alias in $FASTAPI_ALIASES; do
    upper=$(printf '%s' "$alias" | tr '[:lower:]' '[:upper:]')
    title=$(printf '%s' "$alias" | awk '{print toupper(substr($0,1,1)) substr($0,2)}')
    for variant in "$alias" "$upper" "$title"; do
        expect_reject "image.tag=$variant" "is a floating tag" \
            "$FASTAPI" "${FASTAPI_OK[@]}" --set-string "image.tag=$variant"
    done
done

echo "image.tag (vllm):"
for alias in $VLLM_ALIASES; do
    upper=$(printf '%s' "$alias" | tr '[:lower:]' '[:upper:]')
    for variant in "$alias" "$upper"; do
        expect_reject "image.tag=$variant" "is a floating tag" \
            "$VLLM" "${VLLM_OK[@]}" --set-string "image.tag=$variant"
    done
done

# ---------------------------------------------------------------
# 2. Exact membership, not substring. An immutable tag that merely
#    CONTAINS a floating word must still render — over-rejection is
#    how a guard becomes the thing the next operator silences.
# ---------------------------------------------------------------
echo "accepted pins (exact-match, not substring):"
for tag in v0.1.0 1.2.3 nightly-20261204 latest-stable v1-main sha-abc1234 17-alpine; do
    expect_accept "image.tag=$tag" "$FASTAPI" "${FASTAPI_OK[@]}" --set-string "image.tag=$tag"
done

# ---------------------------------------------------------------
# 3. Required pins. Empty is a different refusal from floating and
#    must say so.
# ---------------------------------------------------------------
echo "required pins:"
expect_reject "image.tag unset" "image.tag is required" \
    "$FASTAPI" --set image.repository=example/app
expect_reject "image.repository unset" "image.repository is required" \
    "$FASTAPI" --set image.tag=v0.1.0
expect_reject "vllm image.tag unset" "image.tag is required" \
    "$VLLM" --set image.repository=vllm/vllm-openai --set-string image.tag=

# ---------------------------------------------------------------
# 4. schemaJob.image — the one COMPOUND reference in the repo. The
#    registry-port cases are the reason this file exists: before
#    2026-12-17 `registry:5000/postgres` rendered clean, because the
#    no-tag branch tested `contains ":"` against the whole string
#    and a port satisfies it.
# ---------------------------------------------------------------
echo "schemaJob.image (compound reference):"
expect_reject "registry:5000/postgres (port colon, no tag)" "has no explicit tag" \
    "$FASTAPI" "${FASTAPI_OK[@]}" --set-string "schemaJob.image=registry:5000/postgres"
expect_reject "localhost:5000/postgres (port colon, no tag)" "has no explicit tag" \
    "$FASTAPI" "${FASTAPI_OK[@]}" --set-string "schemaJob.image=localhost:5000/postgres"
expect_reject "postgres (bare name)" "has no explicit tag" \
    "$FASTAPI" "${FASTAPI_OK[@]}" --set-string "schemaJob.image=postgres"
expect_reject "postgres: (bare colon)" "ends in a bare colon" \
    "$FASTAPI" "${FASTAPI_OK[@]}" --set-string "schemaJob.image=postgres:"
expect_reject "postgres:latest" "has floating tag" \
    "$FASTAPI" "${FASTAPI_OK[@]}" --set-string "schemaJob.image=postgres:latest"
expect_reject "registry:5000/postgres:latest" "has floating tag" \
    "$FASTAPI" "${FASTAPI_OK[@]}" --set-string "schemaJob.image=registry:5000/postgres:latest"
expect_reject "registry:5000/postgres:LATEST" "has floating tag" \
    "$FASTAPI" "${FASTAPI_OK[@]}" --set-string "schemaJob.image=registry:5000/postgres:LATEST"
expect_accept "postgres:17.2-alpine" \
    "$FASTAPI" "${FASTAPI_OK[@]}" --set-string "schemaJob.image=postgres:17.2-alpine"
expect_accept "postgres@sha256:<hash> (digest)" \
    "$FASTAPI" "${FASTAPI_OK[@]}" --set-string "schemaJob.image=postgres@sha256:0123456789abcdef"
expect_accept "registry:5000/x@sha256:<hash> (port + digest)" \
    "$FASTAPI" "${FASTAPI_OK[@]}" --set-string "schemaJob.image=registry:5000/x@sha256:0123456789abcdef"
expect_accept "ghcr.io/MyTeam/Postgres:17.2 (OCI path case preserved)" \
    "$FASTAPI" "${FASTAPI_OK[@]}" --set-string "schemaJob.image=ghcr.io/MyTeam/Postgres:17.2"
# Documented non-coverage, asserted so it stays deliberate: the guard
# sits inside `if .Values.schemaJob.enabled`, so a disabled job's
# image is never rendered and never checked. That is correct — the
# value isn't used — but it is a hole if the job is ever moved out
# from behind that conditional.
expect_accept "schemaJob disabled -> image not rendered, not checked" \
    "$FASTAPI" "${FASTAPI_OK[@]}" --set schemaJob.enabled=false \
    --set-string "schemaJob.image=postgres:latest"

# ---------------------------------------------------------------
# 5. Closure: every chart under helm/ must be in the matrix above.
# ---------------------------------------------------------------
echo
covered=" $FASTAPI $VLLM "
uncovered=0
for chartyaml in helm/*/Chart.yaml; do
    [ -e "$chartyaml" ] || continue
    chartdir=$(dirname "$chartyaml")
    case "$covered" in
        *" $chartdir "*) ;;
        *)
            echo "  FAIL  chart $chartdir is not covered by any case in this file" >&2
            uncovered=$((uncovered + 1))
            ;;
    esac
done

if [ "$cases" -eq 0 ]; then
    echo "ERROR: measured 0 cases — this script proved nothing" >&2
    exit 1
fi
if [ "$uncovered" -ne 0 ]; then
    echo "" >&2
    echo "$uncovered chart(s) under helm/ have no guard cases. Add them above." >&2
    exit 1
fi
if [ "$fail" -ne 0 ]; then
    echo "" >&2
    echo "FAILED: $fail of $cases guard cases did not hold." >&2
    exit 1
fi

echo "OK: $pass/$cases image-guard cases held across $(ls -d helm/*/ | wc -l | tr -d ' ') chart(s)"
