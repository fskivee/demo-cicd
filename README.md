# demo-cicd

[![CI](https://github.com/OWNER/REPO/actions/workflows/ci.yml/badge.svg)](https://github.com/OWNER/REPO/actions/workflows/ci.yml)
[![CodeQL](https://github.com/OWNER/REPO/actions/workflows/codeql.yml/badge.svg)](https://github.com/OWNER/REPO/actions/workflows/codeql.yml)

A starting point for a containerised Python service with a secure GitHub Actions
pipeline. The app is a deliberately tiny FastAPI service; the point is the pipeline:
every change is linted, tested, built and **scanned before anything is published**,
and every published image is **signed** and carries an **SBOM** and **build provenance**.

No secrets or third-party accounts are needed: everything runs on GitHub with the
built-in `GITHUB_TOKEN`.

## Pipeline

```mermaid
flowchart LR
    A[lint<br/>ruff] --> B[test<br/>pytest]
    B --> C[docker build]
    C --> D{Trivy scan<br/>image + Dockerfile}
    D -- fixable CRITICAL/HIGH --> X[fail]
    D -- clean --> E[push to GHCR<br/>+ SBOM + provenance]
    E --> F[cosign sign]
```

| Workflow | Runs on | What it does |
|---|---|---|
| [`ci.yml`](.github/workflows/ci.yml) | PRs, push to `main`, `v*` tags | `lint-test`, then `build-scan-push`. Pull requests stop after the scan; `main` and tags also push and sign. |
| [`codeql.yml`](.github/workflows/codeql.yml) | PRs, `main`, weekly | Static analysis of the Python code. |
| [`scheduled-scan.yml`](.github/workflows/scheduled-scan.yml) | Weekly, manual | Re-scans the published `latest` image, because new CVEs appear after an image ships. |
| [`dependabot.yml`](.github/dependabot.yml) | Weekly | Update PRs for Python deps (uv), the base image digest, and the actions. |

### The scan gate

- **Fails** on CRITICAL or HIGH vulnerabilities **that have a fix available**
  (unfixable ones would block you with nothing to do), and on CRITICAL/HIGH
  Dockerfile misconfigurations.
- Build, scan and push happen in **one job**, so the image that is pushed is the
  image that was scanned.
- Results are always written to the run's **summary page**, and the full JSON
  report (all severities) is attached to the run as the `trivy-reports` artifact.
- On repos with code scanning (see below) results also appear in
  **Security → Code scanning**.

### Supply-chain hardening already in place

- Every action pinned to a full commit SHA; Dependabot bumps them.
- Base images pinned by digest; Dependabot bumps them.
- `permissions: {}` at the top of each workflow; each job asks only for what it needs.
- Multi-stage image, runs as an unprivileged user (uid 10001), `pip` removed from
  the runtime image, built-in health check.

## Local development

Requires [uv](https://docs.astral.sh/uv/) and Docker.

```bash
uv sync                          # create .venv with all dependencies
uv run pytest                    # tests + coverage (fails under 90 %)
uv run ruff check . && uv run ruff format --check .
uv run uvicorn app.main:app --reload   # http://localhost:8000/docs

docker build -t demo-cicd:local .
docker run --rm -p 8000:8000 demo-cicd:local
```

Optional: `uvx pre-commit install` runs ruff before every commit.

Run the same scan CI runs, without installing Trivy:

```bash
docker run --rm -v /var/run/docker.sock:/var/run/docker.sock aquasec/trivy:latest \
  image --severity CRITICAL,HIGH --ignore-unfixed --exit-code 1 demo-cicd:local
```

## Adopting this template

1. **Create your repo** from this one (*Use this template*), then replace `OWNER/REPO`
   in the badges above.
2. **Actions** run as-is. The first push to `main` publishes
   `ghcr.io/<owner>/<repo>`.
3. **Package visibility:** new GHCR packages are private. To let anyone pull and
   verify the image, open the package → *Package settings* → *Change visibility*.
4. **Protect `main`** (Settings → Rules → Rulesets → New branch ruleset, target the
   default branch):
   - Require a pull request before merging (1 approval).
   - Require status checks to pass: **`lint-test`** and **`build-scan-push`**
     (add **`analyze`** too if code scanning is on).
   - Block force pushes; restrict deletions.
5. **Dependabot:** in Settings → Code security, turn on Dependabot alerts and
   security updates (free on every repo).

### Public vs private repositories

| Feature | Public | Private |
|---|---|---|
| Scan gate, run summary, JSON report | Free | Free |
| Dependabot alerts and update PRs | Free | Free |
| Security tab (Trivy SARIF, CodeQL) | Free | Requires **GitHub Code Security** (paid) |

The workflows detect this themselves: code scanning is on for public repos and off
for private ones. A private repo that has GitHub Code Security turns it on with the
repository variable **`ENABLE_CODE_SCANNING=true`** (Settings → Secrets and
variables → Actions → Variables). When it is off, the gate still blocks the build;
only the Security-tab upload and CodeQL are skipped.

## Accepting a risk

When a finding cannot be fixed yet and has been reviewed, add its ID to
[`.trivyignore`](.trivyignore) with a reason, an owner and an expiry date:

```text
CVE-2099-0000  # reason: code path not reachable; owner: platform-team; expires: 2099-01-01
```

Prefer upgrading the dependency or base image; review the file regularly.

## Verifying a published image

Signature (keyless, tied to this repo's CI workflow):

```bash
cosign verify ghcr.io/OWNER/REPO:latest \
  --certificate-identity-regexp '^https://github.com/OWNER/REPO/.github/workflows/ci.yml@' \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

SBOM and build provenance:

```bash
docker buildx imagetools inspect ghcr.io/OWNER/REPO:latest --format '{{ json .SBOM }}'
docker buildx imagetools inspect ghcr.io/OWNER/REPO:latest --format '{{ json .Provenance }}'
```

## Extending

- **Multi-arch images:** add `docker/setup-qemu-action` and `platforms: linux/amd64,linux/arm64`
  to the push step (scan each platform, or scan the pushed digest).
- **Deployment:** add a job that `needs: build-scan-push`, deploys the signed digest
  and verifies the signature first.
