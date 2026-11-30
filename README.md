# Formlabs DevOps home assignment

This fork packages the small Flask app in `helloapp/` as a Docker image, deploys it to Kubernetes with a Helm chart, and adds a GitHub Actions pipeline that tests, builds, publishes and deploys it whenever a change is pushed. The original task is at the [bottom of this file](#the-assignment).

Each commit message explains the reasoning behind its piece, and the files themselves are commented.

## Repository layout

| Path | What it is |
|---|---|
| `helloapp/` | The Flask app (`app.py`) and its unit test (`test.py`) |
| `requirements.txt` | Pinned Python dependencies |
| `dockerfile` | Builds the production image |
| `helm-chart/helloapp/` | Helm chart: a Deployment and a Service |
| `.github/workflows/build.yaml` | CI/CD pipeline |

## Running it locally

Run these from the repository root.

**Docker image**:

```
docker build -f dockerfile -t helloapp:1.0.0 .
docker run --rm -p 8080:8080 helloapp:1.0.0
curl localhost:8080
```

**Kubernetes with Minikube**: the chart's default image tag is the chart's `appVersion` (1.0.0), so the image built above can be loaded straight into Minikube:

```
minikube image load helloapp:1.0.0
helm install helloapp helm-chart/helloapp
kubectl port-forward svc/helloapp 8080:80
curl localhost:8080
```

## Docker image

- **Two stages.** The first installs the dependencies into a virtualenv. The second copies only that virtualenv and the app code onto a clean base, so pip and its caches don't end up in the image.
- **`python:3.13-slim` base.** The app needs no system packages, so the slim variant keeps the image to about 200 MB.
- **Dependencies are installed before the code is copied**, so Docker reuses the cached dependency layer until `requirements.txt` changes.
- **Runs as a non-root user.** It uses the base image's built-in `nobody` user (uid 65534) rather than creating a new one. The user is given as a number so Kubernetes' `runAsNonRoot` check can verify it.
- **gunicorn serves the app**, since Flask's built-in server is for development only. gunicorn runs as the container's main process, so it receives the stop signal and shuts down cleanly when Kubernetes stops the pod.
- **`--no-control-socket`.** gunicorn 27 opens an admin socket in the user's home directory by default. A container doesn't need it, and `nobody` has no home directory to write it to.
- **Tests don't run inside the image build.** CI runs them before building, on the same Python version and the same pinned dependencies.

## Helm chart

Generated with `helm create` and trimmed to the simplest setup the task asks for: a Deployment and a ClusterIP Service.

**Removed from the generated chart:**

- **Ingress and HTTPRoute:** no ingress is needed; the Service is reached with `kubectl port-forward`.
- **HorizontalPodAutoscaler:** a fixed number of pods is enough for this app.
- **ServiceAccount:** the app never calls the Kubernetes API. The pod uses the namespace's default account and doesn't mount its token.
- **NOTES.txt and the `helm test` pod.**

**Main settings in `values.yaml`:**

| Value | Default | Why |
|---|---|---|
| `replicaCount` | `2` | One pod keeps serving while the other restarts or rolls out |
| `image.repository` / `image.tag` | `helloapp` / chart `appVersion` | CI overrides both with the GHCR image and the commit SHA |
| `imagePullSecrets` | `[]` | CI sets this so the cluster can pull the private GHCR image |
| `containerPort` | `8080` | The port gunicorn listens on |
| `service.port` | `80` | The port the Service exposes; it forwards to `containerPort` |
| liveness and readiness probes | `GET /` | The app has no health endpoint, so both check the home page |

## CI/CD pipeline

One workflow, [`.github/workflows/build.yaml`](.github/workflows/build.yaml), with three jobs that each start only if the previous one passed:

1. **test:** installs the requirements on Python 3.13 (the same version as the image) and runs the unit tests.
2. **build:**
   - Builds the image and tags it with the commit SHA, so every image maps to exactly one commit.
   - Smoke test: starts the container and calls it with `curl`. This catches problems unit tests can't, such as a file missing from the image, a wrong start command or a permission error.
   - Pushes the image to GitHub Container Registry (GHCR) as `ghcr.io/nas-yahaya/helloapp:<sha>`.
3. **deploy:**
   - Creates a temporary [kind](https://kind.sigs.k8s.io/) cluster on the runner and gives it a pull secret for GHCR.
   - Runs `helm upgrade --install --wait`, which fails the job if the pods don't become ready within 2 minutes.
   - Port-forwards the Service and calls the app.
   - If any step fails, prints the resources, pod descriptions and logs. The cluster is deleted when the run ends, so this is the only chance to see what went wrong.

**What runs when:**

| Event | Jobs |
|---|---|
| Pull request to `main` | test, build (no push) |
| Push to `main`, including merging a PR | test, build and push, deploy |
| Manual run from the Actions tab | test, build and push, deploy |

### Design decisions

- **Pull requests don't publish or deploy.** Merging a PR is a push to `main`, which runs the full pipeline anyway, so deploying on the PR too would do everything twice.
- **Why a temporary kind cluster.** GitHub's runners can't reach a local Minikube, and I don't have a cluster they can access. kind runs Kubernetes inside the runner and pulls the image from GHCR the way a real cluster would, so the deploy is tested for real and then thrown away.
- **No `--rollback-on-failure`.** On a temporary cluster every deploy is a first install, so there's nothing to roll back to. Helm would only uninstall the release, deleting the failed pods before their logs could be captured.
- **One workflow.** Deploy could move to its own workflow if there were other triggers, such as promoting between environments or deploying on releases.
- **Least-privilege permissions.** Each job gets only what it needs: `packages: write` to push the image, `packages: read` to pull it.
- **Helm is pinned (v4.3.2)** so a new Helm release can't change flags under the pipeline. Helm 4 already renamed `--atomic` to `--rollback-on-failure`, for example.

## Dependency upgrade

The pinned dependencies dated from 2021. Checking them against the [OSV](https://osv.dev/) vulnerability database found 20 known CVEs across four packages. The most relevant were HTTP request smuggling in gunicorn, the production server, and a remote code execution bug in the Werkzeug debugger. All packages are now on their latest releases, which have no known CVEs. Flask 3 depends on `blinker`, which was missing, so it was added.

## Technology choices

| Area | Chosen | Alternatives | Why |
|---|---|---|---|
| Image build | Docker | buildah, kaniko | Available locally and on GitHub's runners with no setup. The Dockerfile would also build with buildah or kaniko. |
| Kubernetes packaging | Helm | Plain manifests, Kustomize | CI can set the image and tag per build with `--set` instead of editing YAML, and Helm's release history makes rollbacks possible on a persistent cluster. |
| Automation | GitHub Actions | Jenkins, Ansible | The repository is already on GitHub, there's no CI server to run, and the built-in `GITHUB_TOKEN` can push to GHCR without extra credentials. |
| Registry | GHCR | Docker Hub, a cloud registry | Lives in the same GitHub account as the code and uses the same token. |
| CI cluster | kind | Minikube, k3s | Runs inside the GitHub runner, and there's an official action to set it up. Minikube is used for local testing. |
| App server | gunicorn | Flask's built-in server | Already in the requirements; Flask's server isn't meant for production. |

## What I'd add for production

- **A persistent cluster** with `--rollback-on-failure` on deploys. For releases Helm can't undo, such as database migrations, developers would choose whether to roll back, for example through a workflow input that defaults to rolling back.
- **Separate deploy workflows per environment** (staging, then production), with GitHub environment approvals before production.
- **A long-lived, read-only registry token** stored as a secret, instead of the job's temporary token.
- **A pod `securityContext`** (`runAsNonRoot`, read-only root filesystem, dropped Linux capabilities). It's left as a comment in the Deployment, since the image already runs as non-root.
- **Resource requests and limits**, and a dedicated `/healthz` endpoint for the probes.
- **HTTPS**, through an ingress or a service mesh, if the app were exposed outside the cluster.
- **Automated security checks:** image scanning (for example Trivy), `pip-audit` in CI, and Dependabot to keep dependencies current.
- **Clean-up of old images in GHCR**, and GitHub Actions pinned to commit SHAs rather than version tags.
- **Docker layer caching in CI.** Set up Buildx with `docker/setup-buildx-action` and build with `docker/build-push-action`, using the GitHub Actions cache (`cache-from: type=gha`, `cache-to: type=gha,mode=max`), so unchanged layers aren't rebuilt on every run.

## How I used AI

I used Claude Code, an AI coding assistant, in VS Code throughout this assignment.

**What the AI did:**
- Audited the dependencies against the OSV vulnerability database and proposed the upgrades.
- Drafted the first versions of the Dockerfile, the Helm chart changes and the workflow.
- Helped debug: gunicorn's control socket failing as a non-root user, and the smoke test's `curl` failing on connection resets.
- Drafted most of this README.

**What I did:**
- Made the design decisions, and often changed or rejected the first draft. For example:
  - Pushing to GHCR and deploying from there, instead of passing the image between jobs as a file.
  - No test stage in the Dockerfile, since CI tests before building.
  - Running as the built-in `nobody` user.
  - Keeping only a Deployment and a Service in the chart.
  - No rollback on the ephemeral cluster.
  - Pull requests only testing and building.
  - Adding resource requests and limits.
- Wrote the commit messages, and added my own comments to the files.
- Ran the builds and tests locally, checked the CI runs, and tested a deliberately failing deploy to see the debug output.

## The assignment

0. Fork this repo.
1. Create a deployable docker image for the application.
    - Feel free to switch up technologies. For example you can use `buildah` instead of Docker.
2. Create a Kubernetes deployment and service for the application.
    - Just aim for the simplest setup, no ingress deployment is needed. Feel free to use Helm.
    - You can use [Minikube](https://minikube.sigs.k8s.io/docs/start/) or [k3s](https://k3s.io/) or any other Kubernetes distribution you are familiar with.
3. Create automation to build, test and deploy the application when a change happens in git.
    - Feel free to switch up technologies. For example you can use an Ansible playbook or a Jenkins pipeline.
4. Send us the fork where you did your work.

### Notes

- Explain as much as possible in the commit message(s) and/or comments if needed. See more on commit messages [here](https://chris.beams.io/posts/git-commit/).
- It would be great if you'd also write about why you choose a certain technology if there are alternatives to consider.
