# Makefile — the entry point this repo did not have.
#
# Before 2026-12-17 nothing in the tree ran anything: no .github/
# workflow, no Makefile, .git/hooks holding only the stock samples,
# and two scripts under scripts/ whose own header said "run this in
# CI". The consequence was not a style problem. Four commits
# (e8650da, 0797a45, f922cad, 5a098fe, f90a75e) built `fail` guards
# into helm/fastapi-app and helm/vllm that refuse floating image
# tags, 29 pytest cases cover the fail-secure password rule and the
# bounded vLLM read, and the only way any of it ran was a human
# remembering the command. `make check` is now that memory.
#
#   make lint         ruff over the tracked Python (code/, notebooks/)
#   make test         pytest over code/tests
#   make helm-lint    helm lint both charts with pinned image values
#   make helm-guards  render the charts against the image-value matrix
#   make helm-drift   diff the helpers copied between the two charts
#   make check        all of the above, in that order
#
# NOT run by `make check`, and deliberately so: anything that needs
# AWS credentials or a running Docker daemon. `terragrunt validate`
# under terraform/ reaches for a backend, and docker-compose needs a
# daemon; both would turn a local check into a credentials prompt.
# The terraform side is covered by review, not by this file.

PY := $(shell [ -x .venv/bin/python ] && echo .venv/bin/python || echo python3)
CHARTS := helm/fastapi-app helm/vllm

.PHONY: check lint test helm-lint helm-guards helm-drift

check: lint test helm-lint helm-guards helm-drift
	@echo ""
	@echo "all checks passed"

lint:
	@echo "== ruff =="
	$(PY) -m ruff check .

test:
	@echo "== pytest =="
	$(PY) -m pytest code/tests -q

# helm lint renders the templates, so it reaches the `fail` guards —
# but only for the values it is given. Passing a PINNED tag here is
# the point: this target answers "does the chart render at all", and
# helm-guards answers "does it refuse what it claims to refuse".
# Running lint with the chart defaults would fail on the required
# pins and say nothing about either question.
helm-lint:
	@echo "== helm lint =="
	helm lint helm/fastapi-app \
		--set image.repository=example.dkr.ecr.us-east-1.amazonaws.com/fastapi-app \
		--set image.tag=v0.1.0
	helm lint helm/vllm \
		--set image.repository=vllm/vllm-openai \
		--set image.tag=v0.15.1

helm-guards:
	@echo "== image-pin guards =="
	./scripts/check-helm-guards.sh

helm-drift:
	@echo "== shared helper drift =="
	./scripts/check-helper-drift.sh
