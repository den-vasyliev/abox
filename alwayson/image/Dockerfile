# alwayson for abox (standalone Deployment and Agent Substrate actor): the
# alwayson binary plus the two stdio MCP servers it starts, as it does on a
# laptop: github-mcp-server and kubernetes-mcp-server (--mcp-server=<name>=cmd:...).
# The alwayson source comes in as the named build context "alwayson"
# (make alwayson-publish: the public repository by default).
FROM --platform=$BUILDPLATFORM golang:1.27-alpine AS build
ARG TARGETOS TARGETARCH
WORKDIR /src
COPY --from=alwayson go.mod go.sum ./
RUN go mod download
COPY --from=alwayson . .
RUN CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH go build -trimpath -ldflags="-s -w" -o /alwayson ./cmd/alwayson

# The ax CLI: the chart uses it to start alwayson as an AX Task.
FROM build AS ax
RUN case "$TARGETARCH" in \
      amd64) sum=9ec0357239ee49ec2ec471dce853983acc8ce2b73c862693b6689f1e6dd88839 ;; \
      arm64) sum=5d8483e4ce7823706346e87ce93948238ab8d98ddc01b3593c79c1d9b362a5a6 ;; \
      *) exit 1 ;; esac \
 && wget -q -O /tmp/ax.tgz "https://github.com/google/ax/releases/download/v0.4.0-rc.2/ax_linux_${TARGETARCH}.tar.gz" \
 && echo "$sum  /tmp/ax.tgz" | sha256sum -c - && tar -xzf /tmp/ax.tgz -C / ax

FROM ghcr.io/github/github-mcp-server:v2.3.0 AS github
FROM quay.io/containers/kubernetes_mcp_server:v0.1.3 AS kubernetes

# busybox: the entrypoint is a shell script (kubeconfig for the actor).
FROM busybox:1.37-musl
COPY --from=build /alwayson /usr/local/bin/alwayson
# busybox has no root certificates: without them no HTTPS call can be verified.
COPY --from=build /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --from=ax /ax /usr/local/bin/ax
COPY --from=github /server/github-mcp-server /usr/local/bin/github-mcp-server
COPY --from=kubernetes /app/kubernetes-mcp-server /usr/local/bin/kubernetes-mcp-server
COPY --chmod=0644 k8s-mcp.toml /etc/alwayson/k8s-mcp.toml
# the mode of the checkout depends on the umask: set it here
COPY --chmod=0755 entrypoint.sh /entrypoint.sh
USER 65532:65532
ENV HOME=/tmp
ENTRYPOINT ["/entrypoint.sh"]
