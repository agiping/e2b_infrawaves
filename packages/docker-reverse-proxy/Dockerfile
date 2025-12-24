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

WORKDIR /build/docker-reverse-proxy
COPY ./docker-reverse-proxy/go.mod ./docker-reverse-proxy/go.sum ./
RUN go mod download

# Copy source code
WORKDIR /build

COPY ./shared/pkg ./shared/pkg

COPY ./docker-reverse-proxy/internal ./docker-reverse-proxy/internal
COPY ./docker-reverse-proxy/main.go ./docker-reverse-proxy/main.go
COPY ./docker-reverse-proxy/Makefile ./docker-reverse-proxy/Makefile

WORKDIR /build/docker-reverse-proxy

ARG COMMIT_SHA
RUN make build COMMIT_SHA=${COMMIT_SHA}

RUN chmod +x /build/docker-reverse-proxy/bin/docker-reverse-proxy

FROM mp-bp-cn-shanghai.cr.volces.com/e2b/alpine:${ALPINE_VERSION}

COPY --from=builder /build/docker-reverse-proxy/bin/docker-reverse-proxy .

ENTRYPOINT ["./docker-reverse-proxy"]
