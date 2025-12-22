ARG GOLANG_VERSION=1.24.7
ARG ALPINE_VERSION=3.22

#FROM golang:${GOLANG_VERSION}-alpine${ALPINE_VERSION} AS builder
FROM mp-bp-cn-shanghai.cr.volces.com/e2b/golang:${GOLANG_VERSION}-alpine${ALPINE_VERSION} AS builder

RUN apk add --no-cache make git

# Set Go proxy for faster downloads
# Use Chinese proxy: https://goproxy.cn,direct
# Or official proxy: https://proxy.golang.org,direct
ARG GOPROXY=https://goproxy.cn,direct
ARG GOSUMDB=sum.golang.google.cn
ENV GOPROXY=${GOPROXY}
ENV GOSUMDB=${GOSUMDB}

# Cached golang dependencies
WORKDIR /build/packages/shared
COPY ./packages/shared/go.mod ./packages/shared/go.sum ./
RUN go mod download

WORKDIR /build/packages/db
COPY ./packages/db/go.mod ./packages/db/go.sum ./
RUN go mod download

WORKDIR /build/packages/clickhouse
COPY ./packages/clickhouse/go.mod ./packages/clickhouse/go.sum ./
RUN go mod download

WORKDIR /build/packages/api
COPY ./packages/api/go.mod ./packages/api/go.sum ./
RUN go mod download

WORKDIR /build/packages/warmup-service
COPY ./packages/warmup-service/go.mod ./packages/warmup-service/go.sum ./
RUN go mod download

# Copy source code
WORKDIR /build

COPY ./packages/shared/pkg ./packages/shared/pkg
COPY ./packages/db/client ./packages/db/client
COPY ./packages/db/queries ./packages/db/queries
COPY ./packages/db/types ./packages/db/types
COPY ./packages/api/pkg/warmup ./packages/api/pkg/warmup

COPY ./packages/warmup-service/cmd ./packages/warmup-service/cmd
COPY ./packages/warmup-service/internal ./packages/warmup-service/internal

WORKDIR /build/packages/warmup-service

RUN CGO_ENABLED=0 go build -o bin/warmup-service ./cmd/server/main.go

RUN chmod +x /build/packages/warmup-service/bin/warmup-service

#FROM alpine:${ALPINE_VERSION}
FROM mp-bp-cn-shanghai.cr.volces.com/e2b/alpine:${ALPINE_VERSION}

# Install ca-certificates for HTTPS requests and wget for healthcheck
RUN apk add --no-cache ca-certificates wget

COPY --from=builder /build/packages/warmup-service/bin/warmup-service /usr/local/bin/warmup-service

# Set Gin server to the production mode
ENV GIN_MODE=release

EXPOSE 8080

ENTRYPOINT [ "/usr/local/bin/warmup-service" ]

