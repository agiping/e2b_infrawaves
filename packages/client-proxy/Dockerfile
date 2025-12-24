ARG GOLANG_VERSION=1.24.7
ARG ALPINE_VERSION=3.22

FROM mp-bp-cn-shanghai.cr.volces.com/e2b/golang:${GOLANG_VERSION}-alpine${ALPINE_VERSION} AS builder

# Configure Go proxy to use Chinese mirrors for faster downloads
ENV GOPROXY=https://goproxy.cn,direct
ENV GOSUMDB=sum.golang.google.cn

RUN apk add --no-cache make git

# Cached golang dependencies
WORKDIR /build/shared
COPY ./shared/go.mod ./shared/go.sum ./
RUN go mod download

WORKDIR /build/client-proxy
COPY ./client-proxy/go.mod ./client-proxy/go.sum ./
RUN go mod download

# Copy source code
WORKDIR /build

COPY ./shared/pkg ./shared/pkg

COPY ./client-proxy/internal ./client-proxy/internal
COPY ./client-proxy/main.go ./client-proxy/main.go
COPY ./client-proxy/Makefile ./client-proxy/Makefile

WORKDIR /build/client-proxy

ARG COMMIT_SHA
RUN make build COMMIT_SHA=${COMMIT_SHA}
RUN chmod +x /build/client-proxy/bin/client-proxy

FROM mp-bp-cn-shanghai.cr.volces.com/e2b/alpine:${ALPINE_VERSION}

COPY --from=builder /build/client-proxy/bin/client-proxy .

ENTRYPOINT ["./client-proxy"]
