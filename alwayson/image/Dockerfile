# alwayson for abox (standalone Deployment and Agent Substrate actor): the
# alwayson binary plus the two stdio MCP servers it starts, as it does on a
# laptop: github-mcp-server and kubernetes-mcp-server (--mcp-server=<name>=cmd:...).
# The alwayson source comes in as the named build context "alwayson"
# (make alwayson-image: the public repository by default).
FROM golang:1.27-alpine AS build
WORKDIR /src
COPY --from=alwayson go.mod go.sum ./
RUN go mod download
COPY --from=alwayson . .
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /alwayson ./cmd/alwayson

FROM ghcr.io/github/github-mcp-server:v2.3.0 AS github
FROM quay.io/containers/kubernetes_mcp_server:v0.1.3 AS kubernetes

# busybox: the entrypoint is a shell script (kubeconfig for the actor).
FROM busybox:1.37-musl
COPY --from=build /alwayson /usr/local/bin/alwayson
COPY --from=github /server/github-mcp-server /usr/local/bin/github-mcp-server
COPY --from=kubernetes /app/kubernetes-mcp-server /usr/local/bin/kubernetes-mcp-server
COPY k8s-mcp.toml /etc/alwayson/k8s-mcp.toml
COPY entrypoint.sh /entrypoint.sh
USER 65532:65532
ENV HOME=/tmp
ENTRYPOINT ["/entrypoint.sh"]
