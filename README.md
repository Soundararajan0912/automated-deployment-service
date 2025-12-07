# AI Agents Deployment Service

Flask-based automation service that exposes REST APIs for provisioning deployments. It orchestrates a comprehensive Bash workflow (`ai_agents_deployment.sh`) that prepares infrastructure, manages GitHub assets, and ships a hardened GitHub Actions pipeline.

## Highlights
- **REST control plane**: `/deploy` APIs queue asynchronous jobs, track progress, and stream script logs.
- **Deployment script**: Installs prerequisites, configures nginx, Docker, repo/environment secrets, builds artifacts, and publishes GitHub workflows.
- **Workflow hygiene**: Automatic YAML sanitizing, validation, and fallback generation keep Actions pipelines shippable.
- **Observability**: Structured logging, job output buffers, and `/debug/*` helpers make RCA straightforward.
- **Container ready**: Production Dockerfile ships Gunicorn + Flask with health checks and non-root execution.

## Project Layout
| Path | Purpose |
| --- | --- |
| `app.py` | Flask API, job manager, log streaming |
| `ai_agents_deployment.sh` | End-to-end deployment + GitHub automation script |
| `config.py` | Environment-specific configuration helpers |
| `requirements.txt` | Python dependencies |
| `Dockerfile` | Production container image definition |
| `APP_GUIDE.md` | Supplemental functional documentation |
| `.github/copilot-instructions.md` | Copilot guidance for repo-aware assistance |
| `validate_workflow.py` | Standalone workflow YAML validator/fixer |

## Prerequisites
- Python 3.10+
- Bash, Git, and Docker (script handles installation on Ubuntu, but they must exist in other environments)
- GitHub Personal Access Token with repo + workflow scopes (`GITHUB_API_TOKEN`)
- Network access to target repositories and Azure resources defined in secrets.

## Local Development
```bash
python -m venv .venv
source .venv/bin/activate  # Windows: .venv\Scripts\activate
pip install -r requirements.txt
export PORT=5000 DEBUG=true  # optional overrides
python app.py
```
The server listens on `0.0.0.0:<PORT>` (default `5000`) and writes logs to `deployment_service.log` plus STDOUT.

## Docker Workflow
```bash
docker build -t ai-agents-deployment-service:latest .
docker run -d --name ai-agents-deployment \
  -p 5000:5000 \
  -e PORT=5000 -e DEBUG=false \
  -v $(pwd)/ai_agents_deployment.sh:/app/ai_agents_deployment.sh \
  ai-agents-deployment-service:latest
```
The container exposes `/health` for liveness and `/health/detailed` for deeper diagnostics.

## REST API Surface
| Method | Path | Description |
| --- | --- | --- |
| GET | `/` | Service metadata + endpoint catalog |
| GET | `/health` | Lightweight health probe for load balancers |
| GET | `/health/detailed` | Includes script availability, job counters, defaults |
| POST | `/deploy` | Launch deployment with explicit `repo_url`, `app_id`, `location_id` |
| POST | `/deploy/quick` | Fire-and-forget using baked-in defaults, with optional overrides |
| GET | `/deploy/<job_id>/status` | Poll job state and timestamps |
| GET | `/deploy/<job_id>/logs` | Retrieve streamed script output and errors |
| GET | `/deploy/jobs` | Enumerate all active + historical jobs |
| POST | `/debug/test-script` | Dry-run the shell script (`--help`) to verify availability |
| POST | `/debug/validate-workflow` | Submit workflow text and reuse the script validator |

### Example: Start a Deployment
```bash
curl -X POST http://localhost:5000/deploy \
  -H "Content-Type: application/json" \
  -d '{
        "repo_url": "devops-automation-rnd-01",
        "app_id": "tax-risk-detection",
        "location_id": "484c05f1-a0aa-4795-82ba-1cf856770bee"
      }'
```
Response includes a `job_id`. Poll `/deploy/<job_id>/status` and `/logs` until `status` becomes `completed` or `failed`.

## Deployment Script (`ai_agents_deployment.sh`)
Key capabilities:
- **Prerequisite bootstrap**: Installs GitHub CLI, nginx, Docker, jq, and other utilities on Ubuntu hosts.
- **Secrets & env setup**: Manages repo/environment secrets for dev & prod via associative arrays.
- **Nginx port allocation**: Auto-picks next available port, updates reverse proxy templates.
- **GitHub automation**: Generates `.github/workflows/deploy-<repo>.yml`, sanitizes YAML, validates syntax, and pushes commits via `GITHUB_API_TOKEN`.
- **CI/CD hardening**: Adds manual-trigger guards, container health checks, log artifact uploads, RCA automation, and failure issue creation.
- **Diagnostics**: Captures container/system stats, workflow logs, and exposes a `test_workflow_yaml` helper for offline validation.

### Running the Script Manually
```bash
export GITHUB_API_TOKEN="ghp_example_token"
./ai_agents_deployment.sh <repo_url> <app_id> <location_id>
```
- Accepts raw repo names (`devops-rnd-01`) or full git URLs.
- Creates/updates `.github/workflows/deploy-<repo>.yml` in-place.
- Emits colored logs; full transcript available via the Flask job log endpoint.

### Workflow Validation Utility
Use `validate_workflow.py` to lint a workflow outside the main script:
```bash
python validate_workflow.py .github/workflows/deploy-devops-rnd-01.yml
python validate_workflow.py .github/workflows/deploy-devops-rnd-01.yml --fix
```
`--fix` removes emoji, normalizes indentation, and repairs common GitHub Actions expression spacing.

## Monitoring & Logs
- **Application logs**: `deployment_service.log` + stdout/stderr (Gunicorn pipes inside Docker).
- **Job output**: In-memory buffers per `DeploymentJob`, retrievable via `/deploy/<job_id>/logs`.
- **Script telemetry**: CLI prints highlight YAML validation, workflow creation, and failure RCA hints.

## Testing
- **API smoke tests**: Adapt `test_client.py` (not shown here) or use `curl` scripts above.
- **Workflow linting**: `validate_workflow.py` or `/debug/validate-workflow` endpoint.
- **Container**: `docker logs ai-agents-deployment` plus `curl http://localhost:5000/health`.

## Security & Operational Notes
- Always pre-set the `GITHUB_API_TOKEN` before running the shell automation; it must have permission to push workflows and manage secrets.
- `/deploy` enforces parameter validation; sanitize user-provided values upstream if exposing this API beyond trusted operators.
- Secrets are read from environment variables or script-level maps—replace placeholders with real vault-backed exports before production use.
- The job runner executes shell scripts with inherited privileges; restrict access to the API host and rotate tokens regularly.

## Next Steps
1. Replace placeholder secrets in `ai_agents_deployment.sh` with secure sourcing (Vault, Azure Key Vault, etc.).
2. Wire CI to build/push the Docker image and run the workflow validator as a gate.
3. Extend `test_client.py` with assertions for `/debug/*` endpoints once they stabilize.
