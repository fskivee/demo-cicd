# Docker CI/CD template with image scanning — design

Date: 2026-12-20

## Intent

A GitHub repository that teams copy as the starting point for a Dockerized Python
service. The app is deliberately tiny; the value is the pipeline: every change is
linted, tested, built, and its image scanned before anything is published, and
published images are signed and carry an SBOM. A team should get a green, working
pipeline right after copying it, with no accounts or secrets to set up.

First real use: a **public** test repository.

## Goals

- Pipeline: lint → test → Docker build → image + Dockerfile scan → push → sign.
- Block the build on CRITICAL/HIGH vulnerabilities that have a fix available.
- Readable scan results on every run, on any repo (public, private, paid or not).
- Security-tab integration (SARIF + CodeQL) when the repo supports it.
- Supply-chain hygiene: actions pinned by SHA, base image pinned by digest,
  least-privilege `permissions`, Dependabot for all three ecosystems.
- Published images verifiable by anyone (`cosign verify`, SBOM + provenance).
- README that tells a team how to adopt it, including branch-protection setup.

## Non-goals

- Deployment to any environment (no CD beyond publishing the image).
- A real application, database, or auth.
- Multi-arch images (amd64 only; noted as an extension in the README).
- A deliberately vulnerable "break the build" demo branch.

## Anti-goals

- A template that fails out of the box on a free private repo.
- A pipeline where the image pushed is not the image that was scanned.
- Requiring secrets or third-party accounts.

## Approaches considered

| | Scanner / registry | Trade-off |
|---|---|---|
| **A (chosen)** | Trivy + GHCR | Free, GitHub-native, one tool for image + Dockerfile scanning, no secrets. |
| B | Docker Scout + Docker Hub | Good base-image advice, but needs a Docker Hub account and secrets; private repos cost money. |
| C | Grype + Syft | Comparable CVE detection, two tools, no Dockerfile misconfiguration scan. |

Chosen by the user: A.

## Design

### App
- FastAPI service, Python 3.13, `src/` layout: `GET /health`, `GET /hello/{name}`.
- Dependencies managed with **uv** (`pyproject.toml` + `uv.lock`). *My call: current
  best practice, fast in CI, Dependabot supports it.*
- Ruff (lint + format check), pytest with coverage.

### Dockerfile
- Multi-stage: builder stage installs deps with uv into a venv; runtime stage is
  `python:3.13-slim` **pinned by digest**, copies only the venv and app.
- Runs as a non-root user, `HEALTHCHECK` using Python (no curl in slim),
  OCI labels. `.dockerignore` keeps the context small.

### Workflows (`.github/workflows/`)
All actions pinned to commit SHAs with a version comment; top-level
`permissions: {}` and per-job grants; `concurrency` cancels superseded PR runs.

**`ci.yml`** — on pull requests, pushes to `main`, and `v*` tags.
1. `lint-test` job: uv sync, ruff check, ruff format --check, pytest + coverage.
2. `build-scan-push` job (needs lint-test), single job so the pushed image is the
   scanned image:
   - Buildx build with GHA cache, `load: true`.
   - Trivy image scan → **gate**: `severity: CRITICAL,HIGH`, `ignore-unfixed: true`,
     `exit-code: 1`, honours `.trivyignore`.
   - Trivy config scan of the Dockerfile (same gate).
   - Always: table output written to the job summary; full JSON report uploaded
     as a workflow artifact.
   - If code scanning is enabled: SARIF uploaded to the Security tab.
   - On push to `main` / tags only: push to GHCR (tags via `docker/metadata-action`:
     `sha`, `latest` on main, semver on tags), with `sbom: true` and
     `provenance: mode=max`, then **cosign keyless sign** by digest (OIDC).

**`codeql.yml`** — Python CodeQL on PRs, `main`, and weekly; runs only if code
scanning is enabled.

**`scheduled-scan.yml`** — weekly + manual: pulls `ghcr.io/<repo>:latest`, scans
it with Trivy (same gate), summary + SARIF as above. Catches CVEs disclosed after
publication.

**Code scanning switch:** enabled when the repo is public **or** the repository
variable `ENABLE_CODE_SCANNING` is `true` (for private repos with GitHub Code
Security). Otherwise SARIF/CodeQL steps are skipped and the gate still applies.

### Other files
- `.github/dependabot.yml`: `uv`, `docker`, `github-actions`; weekly, grouped
  minor/patch updates.
- `.trivyignore` with a commented example (CVE id + reason + expiry).
- `.pre-commit-config.yaml` with ruff. *My call, optional for developers.*
- `README.md`: what the pipeline does, how to adopt the template, branch
  protection / ruleset settings to require the `lint-test` and `build-scan-push`
  checks, how to verify a published image with `cosign verify`, how to accept a
  risk via `.trivyignore`, private-repo notes.

## Left to the builder
- Exact action versions/SHAs (latest stable at build time).
- Test cases beyond the two endpoints.
- Whether to run the container in CI for a smoke test (nice to have).

## Verification
- Locally: tests pass, ruff clean, `docker build` succeeds, Trivy scan of the
  local image passes (if Docker/Trivy are available on the machine).
- On GitHub: first push to the public test repo shows a green run, results in
  the Security tab, a signed image in GHCR.
