# helloapp: Flask on Kubernetes with Helm and GitHub Actions

[![build and deploy](https://github.com/Nas-yahaya/devops-task/actions/workflows/build.yaml/badge.svg)](https://github.com/Nas-yahaya/devops-task/actions/workflows/build.yaml)

A small Flask app, packaged as a Docker image, deployed to Kubernetes with Helm, and shipped by a GitHub Actions pipeline that tests, builds, publishes and deploys it on every push to `main`. The app itself is a minimal hello-world; the project is about everything around it.

## Stack

| Area | Tool |
|---|---|
| App | Python 3.13, Flask, gunicorn |
| Container | Docker, multi-stage build on `python:3.13-slim` |
| Kubernetes packaging | Helm |
| CI/CD | GitHub Actions |
| Registry | GitHub Container Registry (GHCR) |
| CI cluster | kind (Kubernetes in Docker) |

## Repository layout

| Path | What it is |
|---|---|
| `helloapp/` | The Flask app (`app.py`) and its unit test (`test.py`) |
| `requirements.txt` | Pinned Python dependencies |
| `dockerfile` | Builds the production image |
| `helm-chart/helloapp/` | Helm chart: a Deployment and a Service |
| `.github/workflows/build.yaml` | CI/CD pipeline |

## Pipeline

```
pull request:  test → build → smoke test
push to main:  test → build → smoke test → push to GHCR → deploy to kind → verify
```

1. **test:** runs the unit tests on Python 3.13, the same version as the image.
2. **build:** builds the image tagged with the commit SHA, starts it and checks it responds, then pushes it to GHCR.
3. **deploy:** creates a temporary kind cluster on the runner, installs the chart with `helm upgrade --install --wait`, and calls the app through the Service. If anything fails, it prints the pods, endpoints, events and logs before the cluster is thrown away.

## Run it locally

From the repository root.

**Tests:**

```
pip install -r requirements.txt
python -m unittest -v helloapp.test
```

**Docker:**

```
docker build -f dockerfile -t helloapp:1.0.0 .
docker run --rm -p 8080:8080 helloapp:1.0.0
curl localhost:8080
```

**Kubernetes with Minikube:** the chart's default image tag is its `appVersion` (1.0.0), so the image built above can be loaded straight in:

```
minikube image load helloapp:1.0.0
helm install helloapp helm-chart/helloapp
kubectl port-forward svc/helloapp 8080:80
curl localhost:8080
```

## Design decisions

**Image**
- Two-stage build: dependencies go into a virtualenv in the first stage, and only that virtualenv and the app code are copied into the final image.
- Dependencies are installed before the code is copied, so the dependency layer stays cached until `requirements.txt` changes.
- Runs as the base image's non-root `nobody` user (uid 65534), given as a number so Kubernetes' `runAsNonRoot` check can verify it.
- gunicorn serves the app as the container's main process, so it shuts down cleanly when Kubernetes stops the pod.

**Kubernetes**
- The chart started from `helm create` and was trimmed to a Deployment and a ClusterIP Service. There's no ingress, autoscaler or ServiceAccount, and the pod doesn't mount an API token.
- 2 replicas, with liveness and readiness probes, so one pod keeps serving while the other restarts or rolls out.
- Requests of 50m CPU and 64Mi memory, and a 128Mi memory limit. There's no CPU limit, so the app isn't throttled while the node has spare CPU.

**CI/CD**
- Every image is tagged with its commit SHA, so each deploy maps to exactly one commit.
- Pull requests test and build but don't publish or deploy. Merging is a push to `main`, which runs the full pipeline anyway.
- kind runs Kubernetes inside the GitHub runner and pulls the image from GHCR like a real cluster, so the deploy is tested for real on every change.
- No `--rollback-on-failure`: on a temporary cluster every deploy is a first install, so there's nothing to roll back to, and Helm would delete the failed pods before their logs were captured.
- Each job gets only the permissions it needs, and Helm is pinned to a fixed version.

**Security**
- Upgraded the dependencies, which were pinned to 2021 releases, fixing 20 known CVEs. These included HTTP request smuggling in gunicorn and remote code execution in the Werkzeug debugger.

## Next steps

- A persistent cluster with `--rollback-on-failure` on deploys. For releases Helm can't undo, such as database migrations, developers would choose whether to roll back.
- Separate staging and production deploys, with approval before production and deploys allowed only from `main`.
- A long-lived, read-only registry token stored as a secret, instead of the job's temporary token.
- A pod `securityContext`: read-only root filesystem and dropped Linux capabilities.
- A dedicated `/healthz` endpoint for the probes.
- HTTPS through an ingress, if the app were exposed outside the cluster.
- Image scanning (for example Trivy), `pip-audit` in CI, and Dependabot.
- Docker layer caching in CI, using Buildx and the GitHub Actions cache.
- Clean-up of old images in GHCR, and GitHub Actions pinned to commit SHAs.

## License

Apache License 2.0. See [LICENSE](LICENSE).
