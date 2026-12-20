# Docker CI/CD Template Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A copyable GitHub repo: tiny FastAPI service + pipeline that lints, tests, builds, Trivy-scans (gating), pushes to GHCR, signs and attests the image.

**Architecture:** uv-managed Python package in `src/app`, multi-stage non-root Dockerfile, three GitHub Actions workflows (`ci.yml`, `codeql.yml`, `scheduled-scan.yml`) plus Dependabot. Build, scan and push live in one job so the pushed image is the scanned one.

**Tech Stack:** Python 3.13, FastAPI, uvicorn, uv, ruff, pytest(-cov), Docker Buildx, Trivy (`aquasecurity/trivy-action`), GHCR, cosign (`sigstore/cosign-installer`), CodeQL, Dependabot.

**Spec:** `docs/superpowers/specs/2026-12-20-docker-cicd-template-design.md`

## Global Constraints

- Python `>=3.13`; base image `python:3.13-slim` pinned by `@sha256:` digest.
- Container runs as non-root, listens on `0.0.0.0:8000`.
- Every `uses:` pinned to a full commit SHA with `# vX.Y.Z` comment. Resolve with `gh api repos/<owner>/<repo>/commits/<tag> --jq .sha` (latest stable tag at build time).
- Workflows: top-level `permissions: {}`, grants per job only.
- Trivy gate: `severity: CRITICAL,HIGH`, `ignore-unfixed: true`, `exit-code: 1`, `trivyignores: .trivyignore`.
- Code scanning enabled expression (use verbatim everywhere): `${{ !github.event.repository.private || vars.ENABLE_CODE_SCANNING == 'true' }}`.
- Push/sign only on `push` to `main` or `v*` tags, never on pull requests.
- No secrets other than the built-in `GITHUB_TOKEN`.
- Local machine has Docker but no Trivy: run Trivy locally as `docker run --rm -v //var/run/docker.sock:/var/run/docker.sock aquasec/trivy:latest image ...`.

## Review Focus

1. **Fork pull requests** — `GITHUB_TOKEN` is read-only there: SARIF upload must be skipped (add `github.event.pull_request.head.repo.fork != true` to the SARIF condition) and the gate must still run. → Task 3.
2. **Scheduled scan before any image exists** — scan should fail with a clear job-summary message ("no published image yet"), not a cryptic pull error. → Task 4.
3. **Uppercase owner/repo names** — GHCR refs must be lowercase; scheduled scan computes the ref with `${GITHUB_REPOSITORY,,}`. → Task 4.
4. **Trivy DB download rate limits** — set `TRIVY_DB_REPOSITORY: public.ecr.aws/aquasecurity/trivy-db,ghcr.io/aquasecurity/trivy-db` and `cache: true` on trivy-action. → Tasks 3, 4.
5. **Healthcheck as non-root / without curl** — `HEALTHCHECK` uses `python -c` with `urllib`; container must report `healthy`. → Task 2.

---

### Task 1: Repo, app and tests

**Files:**
- Create: `.gitignore`, `pyproject.toml`, `uv.lock`, `src/app/__init__.py`, `src/app/main.py`, `tests/test_main.py`, `.pre-commit-config.yaml`

**Interfaces:**
- Produces: ASGI app `app.main:app`; `GET /health -> {"status": "ok"}`; `GET /hello/{name} -> {"message": "Hello, {name}!"}`; dev commands `uv run ruff check .`, `uv run ruff format --check .`, `uv run pytest`.

- [ ] **Step 1:** `git init -b main`; add `.gitignore` (Python, `.venv`, `.coverage`, `htmlcov`, `trivy-*.json`, `*.sarif`). Commit the existing `docs/` spec and plan: `git commit -m "docs: add design and plan"`.
- [ ] **Step 2:** `uv init --package --name app --python 3.13` adjusted to `src/app` layout; `uv add fastapi "uvicorn[standard]"`; `uv add --dev ruff pytest pytest-cov httpx`. In `pyproject.toml`: ruff `target-version = "py313"`, `line-length = 100`, lint `select = ["E","F","I","B","UP","S"]` with `S101` ignored in `tests/**`; pytest `addopts = "--cov=app --cov-report=term-missing --cov-fail-under=90"`.
- [ ] **Step 3: Write failing tests** in `tests/test_main.py` using `fastapi.testclient.TestClient(app)`:
  - `test_health`: status 200, json `{"status": "ok"}`
  - `test_hello`: `/hello/World` → `{"message": "Hello, World!"}`
  - `test_hello_unicode`: `/hello/Zoë` → `{"message": "Hello, Zoë!"}`
  - `test_unknown_route`: `/nope` → 404
- [ ] **Step 4:** `uv run pytest` → FAIL (import error).
- [ ] **Step 5:** Implement `src/app/main.py`: `app = FastAPI(title="demo-cicd")`, the two endpoints.
- [ ] **Step 6:** `uv run pytest` → 4 passed, coverage ≥ 90%. `uv run ruff check . && uv run ruff format --check .` → clean.
- [ ] **Step 7:** `.pre-commit-config.yaml` with `astral-sh/ruff-pre-commit` (`ruff-check`, `ruff-format`), rev = latest tag.
- [ ] **Step 8:** Commit `feat: add FastAPI demo app with tests`.

### Task 2: Dockerfile

**Files:**
- Create: `Dockerfile`, `.dockerignore`

**Interfaces:**
- Consumes: `uv.lock`, `app.main:app`.
- Produces: image serving on port 8000, `USER` non-root (uid 10001), `HEALTHCHECK`.

- [ ] **Step 1:** `.dockerignore`: `.git`, `.github`, `.venv`, `tests`, `docs`, `**/__pycache__`, `.coverage`, `*.md` (except none needed).
- [ ] **Step 2:** `Dockerfile`, both stages `FROM python:3.13-slim@sha256:<digest>` (get digest: `docker buildx imagetools inspect python:3.13-slim --format '{{json .Manifest.Digest}}'`):
  - builder: `COPY --from=ghcr.io/astral-sh/uv:<version>@sha256:<digest> /uv /bin/uv`; `ENV UV_COMPILE_BYTECODE=1 UV_LINK_MODE=copy UV_PYTHON_DOWNLOADS=0`; `uv sync --locked --no-dev --no-install-project` (cache mount), then copy `src` and `uv sync --locked --no-dev --no-editable`.
  - runtime: create user `app` uid 10001; `COPY --from=builder --chown=app:app /app/.venv /app/.venv`; `ENV PATH="/app/.venv/bin:$PATH" PYTHONUNBUFFERED=1`; `USER app`; `EXPOSE 8000`; `HEALTHCHECK --interval=30s --timeout=3s --start-period=5s CMD ["python","-c","import urllib.request,sys; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:8000/health').status==200 else 1)"]`; `CMD ["uvicorn","app.main:app","--host","0.0.0.0","--port","8000"]`.
  - OCI labels are added by metadata-action in CI; no hardcoded labels.
- [ ] **Step 3:** `docker build -t demo-cicd:local .` → success.
- [ ] **Step 4:** Smoke: `docker run -d --name demo -p 8000:8000 demo-cicd:local`; `curl -s localhost:8000/health` → `{"status":"ok"}`; after ~10 s `docker inspect -f '{{.State.Health.Status}}' demo` → `healthy`; `docker exec demo id -u` → `10001`; `docker rm -f demo`.
- [ ] **Step 5:** Local scan: Trivy via docker (see Global Constraints) with `--severity CRITICAL,HIGH --ignore-unfixed --exit-code 1 demo-cicd:local` → exit 0. If it fails, report findings; do not suppress.
- [ ] **Step 6:** Commit `feat: add multi-stage non-root Dockerfile`.

### Task 3: CI workflow

**Files:**
- Create: `.github/workflows/ci.yml`, `.trivyignore`

**Interfaces:**
- Consumes: Task 1 commands, Task 2 Dockerfile.
- Produces: required-check job names `lint-test` and `build-scan-push`; image `ghcr.io/<owner>/<repo>` with tags `sha-<short>`, `latest` (main), semver (tags).

- [ ] **Step 1:** `.trivyignore`: header comment explaining format, one commented example `# CVE-2099-0000  # reason: not reachable; owner: team; expires: 2099-01-01`.
- [ ] **Step 2:** `ci.yml` triggers: `pull_request`, `push` branches `[main]` tags `["v*"]`, `workflow_dispatch`. `concurrency: { group: ci-${{ github.ref }}, cancel-in-progress: ${{ github.event_name == 'pull_request' }} }`. `permissions: {}`.
- [ ] **Step 3:** Job `lint-test` (`permissions: contents: read`): checkout (`persist-credentials: false`), `astral-sh/setup-uv` with cache, `uv sync --locked`, ruff check, ruff format --check, pytest.
- [ ] **Step 4:** Job `build-scan-push` (`needs: lint-test`; permissions `contents: read`, `packages: write`, `id-token: write`, `security-events: write`). Steps in order:
  1. checkout; `docker/setup-buildx-action`; `docker/metadata-action` (images `ghcr.io/${{ github.repository }}`, tags: `type=sha`, `type=raw,value=latest,enable={{is_default_branch}}`, `type=semver,pattern={{version}}`, `type=semver,pattern={{major}}.{{minor}}`, `type=ref,event=pr`).
  2. `docker/build-push-action`: `load: true`, `push: false`, `tags: scan-target:${{ github.sha }}`, `cache-from/to: type=gha` (`mode=max`).
  3. Trivy image scan: table format, gate settings from Global Constraints, `output: trivy-image.txt`; env `TRIVY_DB_REPOSITORY` (Review Focus 4), `cache: true`.
  4. Trivy config scan (`scan-type: config`, `scan-ref: .`), same gate.
  5. `if: always()`: append both tables to `$GITHUB_STEP_SUMMARY` inside a ```` ``` ```` block; run Trivy again with `format: json`, `exit-code: 0` → `trivy-report.json`; `actions/upload-artifact` it.
  6. `if: always() && <code-scanning expression> && github.event.pull_request.head.repo.fork != true`: Trivy `format: sarif`, `exit-code: 0` → `trivy.sarif`; `github/codeql-action/upload-sarif` with `category: trivy-image`.
  7. `if: github.event_name == 'push'`: `docker/login-action` to `ghcr.io` with `GITHUB_TOKEN`; `docker/build-push-action` again with same cache, `push: true`, metadata tags/labels, `sbom: true`, `provenance: mode=max` (id `push`).
  8. Same condition: `sigstore/cosign-installer`; `cosign sign --yes ghcr.io/${REPO,,}@${{ steps.push.outputs.digest }}` (lowercase the repo in bash).
- [ ] **Step 5: Verify:** `docker run --rm -v "$(pwd):/repo" -w //repo rhysd/actionlint:latest` → no output, exit 0.
- [ ] **Step 6:** Commit `ci: add lint, test, build, scan and publish workflow`.

### Task 4: CodeQL, scheduled scan, Dependabot

**Files:**
- Create: `.github/workflows/codeql.yml`, `.github/workflows/scheduled-scan.yml`, `.github/dependabot.yml`

- [ ] **Step 1:** `codeql.yml`: triggers PR, push main, `schedule: cron "23 4 * * 1"`; job `analyze` with `if: <code-scanning expression>`, permissions `contents: read`, `security-events: write`; `github/codeql-action/init` (`languages: python`, `build-mode: none`) + `analyze`.
- [ ] **Step 2:** `scheduled-scan.yml`: `schedule: cron "17 5 * * 1"` + `workflow_dispatch`; job `rescan`, permissions `contents: read`, `packages: read`, `security-events: write`. Steps: compute `IMAGE=ghcr.io/${GITHUB_REPOSITORY,,}:latest`; login to GHCR; `docker manifest inspect "$IMAGE"` — on failure write "No published image yet — push to main first." to the summary and `exit 1` (Review Focus 2); Trivy image scan with gate + summary table; SARIF upload under the code-scanning expression with `category: trivy-scheduled`. Checkout needed for `.trivyignore`.
- [ ] **Step 3:** `dependabot.yml` version 2: ecosystems `uv` (dir `/`), `docker` (dir `/`), `github-actions` (dir `/`); each `schedule.interval: weekly`, group `minor-and-patch` with `update-types: [minor, patch]`.
- [ ] **Step 4: Verify:** actionlint (Task 3 command) clean; `python -c "import yaml,sys; yaml.safe_load(open('.github/dependabot.yml'))"` (use `uv run --with pyyaml`) succeeds.
- [ ] **Step 5:** Commit `ci: add CodeQL, weekly image rescan and Dependabot`.

### Task 5: README

**Files:**
- Create: `README.md`

- [ ] **Step 1:** Sections: overview + pipeline diagram (mermaid flowchart lint→test→build→scan→push→sign); badges (CI, CodeQL) with `OWNER/REPO` placeholders; local dev (`uv sync`, `uv run pytest`, `docker build`, local Trivy via docker); adopting the template (use as template, enable Actions, set package visibility); branch protection ruleset (require PR, require checks `lint-test` + `build-scan-push`, block force-push); code scanning switch and private-repo costs (Code Security paid, Dependabot free); accepting a risk via `.trivyignore`; verifying an image: `cosign verify ghcr.io/OWNER/REPO:latest --certificate-identity-regexp 'https://github.com/OWNER/REPO/.github/workflows/ci.yml@.*' --certificate-oidc-issuer https://token.actions.githubusercontent.com` and `docker buildx imagetools inspect ... --format '{{json .SBOM}}'`; extensions (multi-arch, deploy).
- [ ] **Step 2:** Commit `docs: add README`.

### Task 6: Publish to public test repo (needs user confirmation)

- [ ] **Step 1:** Ask the user for the repo name and confirm before creating it; then `gh repo create <name> --public --source . --push`.
- [ ] **Step 2:** `gh run watch` the CI run → both jobs green; `gh run list` shows CodeQL green.
- [ ] **Step 3:** Confirm: Security → Code scanning shows Trivy + CodeQL analyses; package `ghcr.io/<owner>/<repo>:latest` exists; `cosign verify` (README command) succeeds (via `docker run --rm cgr.dev/chainguard/cosign verify ...` if cosign isn't installed).
- [ ] **Step 4:** Trigger `gh workflow run scheduled-scan.yml` → green.
