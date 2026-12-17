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
# outcome here. Run from the repo root via `make check` — this file
# used to say "in CI and in a pre-commit hook", and this repo has
# neither: no .github/ workflow, and .git/hooks held only the stock
# samples. A guard's own usage line is a fact claim about where it
# runs, and that one was false for as long as the file existed.
# Exits 0 when the shared bodies are byte-identical (modulo the
# chart-name prefix on `include` references inside the body); exits
# 1 with a unified diff when they differ.
#
# The script compares the BODY of each named define, not the define
# header, so `vllm.floatingTags` and `fastapi-app.floatingTags` are
# considered equivalent when their bodies match after stripping the
# chart-local prefix from any `include "<prefix>.<name>"` call.

set -euo pipefail

FASTAPI_HELPERS="helm/fastapi-app/templates/_helpers.tpl"
VLLM_HELPERS="helm/vllm/templates/_helpers.tpl"

# The names whose bodies must match across both charts.
# rejectFloatingImageRef is NOT in this list because it lives only in
# fastapi-app — vllm has no compound-image field, so there is nothing
# to compare it against.
SHARED_DEFINES=(floatingTags rejectFloatingTag)

# Defines that exist in BOTH charts and are deliberately NOT compared.
# These are the Helm scaffold helpers: each chart renders its own
# name, so the bodies agree today only because the scaffold is the
# same, and an intentional divergence in one chart is not drift.
#
# This second list is what makes the check a closure rather than an
# allowlist. SHARED_DEFINES alone is DISCOVERY; what is PROTECTED is
# every define present in both files, and the two sets are not the
# same thing: the previous version hardcoded two names and would have
# printed OK for a third helper copied into both charts, which is the
# exact duplication this file exists to police. The guard below
# measures the intersection and fails when a member is in neither
# list, so adding a shared helper forces a decision instead of
# inheriting silence. Same shape as cumetric's @shared_pairs
# manifest, which caught a divergence its author introduced.
INDEPENDENT_DEFINES=(name fullname labels selectorLabels)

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

# --- closure: every define present in BOTH charts must be classified ---
list_defines() {
    local file="$1" prefix="$2"
    grep -o 'define "'"$prefix"'\.[^"]*"' "$file" \
        | sed 's/define "'"$prefix"'\.//; s/"$//' \
        | sort
}

fastapi_defines=$(list_defines "$FASTAPI_HELPERS" "fastapi-app")
vllm_defines=$(list_defines "$VLLM_HELPERS" "vllm")

if [ -z "$fastapi_defines" ] || [ -z "$vllm_defines" ]; then
    echo "ERROR: read 0 defines out of one of the helper files — the" >&2
    echo "       classification check below would measure nothing." >&2
    exit 1
fi

both=$(comm -12 <(printf '%s\n' "$fastapi_defines") <(printf '%s\n' "$vllm_defines"))
# Space-delimited copy for membership tests. `$both` is newline-
# separated, and a `case " $both " in *" x "*)` against a newline-
# separated string never matches — a membership test that silently
# answers "absent" for every member is the worst kind of guard.
both_sp=" $(printf '%s\n' "$both" | tr '\n' ' ')"
classified=" ${SHARED_DEFINES[*]} ${INDEPENDENT_DEFINES[*]} "
unclassified=0
for name in $both; do
    case "$classified" in
        *" $name "*) ;;
        *)
            echo "ERROR: define '$name' exists in BOTH charts and is in neither" >&2
            echo "       SHARED_DEFINES nor INDEPENDENT_DEFINES. Decide which:" >&2
            echo "       a copied guard belongs in SHARED (and gets diffed);" >&2
            echo "       a per-chart helper belongs in INDEPENDENT." >&2
            unclassified=$((unclassified + 1))
            ;;
    esac
done
if [ "$unclassified" -ne 0 ]; then
    fail=1
fi

# A name in SHARED_DEFINES that is NOT in both charts is the inverse
# failure: the manifest claims a comparison that is not happening.
for name in "${SHARED_DEFINES[@]}"; do
    case "$both_sp" in
        *" $name "*) ;;
        *)
            echo "ERROR: SHARED_DEFINES names '$name' but it is not present in both" >&2
            echo "       charts — the comparison it claims is not being made." >&2
            fail=1
            ;;
    esac
done

if [ "$fail" -ne 0 ]; then
    echo "" >&2
    echo "Shared helpers in helm/fastapi-app and helm/vllm have drifted." >&2
    echo "Edit both files in the same commit, or migrate to a library chart." >&2
    exit 1
fi

shared_n=${#SHARED_DEFINES[@]}
both_n=$(printf '%s\n' "$both" | grep -c . || true)
echo "OK: shared helper bodies match across helm/fastapi-app and helm/vllm"
echo "    ${both_n} define(s) present in both charts, all classified:"
echo "    ${shared_n} diffed (${SHARED_DEFINES[*]}),"
echo "    ${#INDEPENDENT_DEFINES[@]} deliberately independent (${INDEPENDENT_DEFINES[*]})"
