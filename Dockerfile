# Builder stage: only this stage needs curl, it never reaches the final image
FROM python:3.15.3-alpine3.24 AS builder

# ash supports pipefail, so a failing step inside a pipe like the checksum check stops the build instead of passing silently
SHELL ["/bin/ash", "-eo", "pipefail", "-c"]

# sha256 checksums pinned from upstream's own sops-v3.13.3.checksums.txt, verified out-of-band since this binary handles every stack's secrets
ARG SOPS_VERSION=3.13.3
ARG SOPS_SHA256_AMD64=e5bec3346a873ae91d871550f3e698c1aad962aff462a080e40f25fde17fef6b
ARG SOPS_SHA256_ARM64=53b0abacd38ef1b12a66d6c100956691b9cefce018d91f81e73ddf7438b94d77

RUN apk add --no-cache curl ca-certificates \
    && ARCH=$(case "$(apk --print-arch)" in x86_64) echo amd64;; aarch64) echo arm64;; *) apk --print-arch;; esac) \
    && SHA256=$(if [ "$ARCH" = "amd64" ]; then echo "$SOPS_SHA256_AMD64"; else echo "$SOPS_SHA256_ARM64"; fi) \
    && curl -fsSL --retry 5 --retry-connrefused --connect-timeout 30 -o /usr/local/bin/sops \
        "https://github.com/getsops/sops/releases/download/v${SOPS_VERSION}/sops-v${SOPS_VERSION}.linux.${ARCH}" \
    && echo "${SHA256}  /usr/local/bin/sops" | sha256sum -c - \
    && chmod +x /usr/local/bin/sops

# Final stage: only what's needed to run, no curl, no build tooling
FROM python:3.15.3-alpine3.24

# CI passes the build date, so the first build of a new day reruns apk upgrade instead of reusing the cached layer
ARG APK_REFRESH

# Runs as root since docker.sock is root-equivalent anyway; apk upgrade picks up alpine security backports, and the host-owned repos under /repository need git's safe.directory
RUN apk upgrade --no-cache \
    && apk add --no-cache git docker-cli docker-cli-compose ca-certificates tzdata \
    && git config --system --add safe.directory '/repository/*'

COPY --from=builder /usr/local/bin/sops /usr/local/bin/sops

WORKDIR /app
COPY docker_operator ./docker_operator
COPY pyproject.toml ./
# pip, setuptools and msgpack are only needed to install the app and their bundled copies lag security fixes, so they're removed afterwards
RUN pip install --no-cache-dir . \
    && pip uninstall -y setuptools msgpack \
    && python -m pip uninstall -y pip \
    && rm -rf /app/pyproject.toml /app/*.egg-info /root/.cache

ENV DATA_DIR=/data DEPLOY_DIR=/deploy LOG_DIR=/logs LISTEN_HOST=0.0.0.0 LISTEN_PORT=8080 TZ=UTC

HEALTHCHECK --interval=30s --timeout=3s --start-period=10s --retries=3 \
    CMD ["python", "-m", "docker_operator", "--healthcheck"]

ENTRYPOINT ["python", "-m", "docker_operator"]
