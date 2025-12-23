ARG GOLANG_VERSION=1.24.7
ARG ALPINE_VERSION=3.22

# Builder stage
FROM mp-bp-cn-shanghai.cr.volces.com/e2b/golang:${GOLANG_VERSION}-alpine${ALPINE_VERSION} AS builder

# Configure Go proxy to use Chinese mirrors for faster downloads
ENV GOPROXY=https://goproxy.cn,direct
ENV GOSUMDB=sum.golang.google.cn

# Cached golang dependencies
WORKDIR /build/shared
COPY ./shared/go.mod ./shared/go.sum ./
RUN go mod download

WORKDIR /build/db
COPY ./db/go.mod ./db/go.sum ./
RUN go mod download

# Copy source code
WORKDIR /build

COPY ./shared/pkg ./shared/pkg

COPY ./db/scripts/migrator.go ./db/scripts/migrator.go
COPY ./db/migrations/ ./db/migrations

WORKDIR /build/db

RUN go build -o ./bin/migrator ./scripts/migrator.go
RUN chmod +x ./bin/migrator

FROM mp-bp-cn-shanghai.cr.volces.com/e2b/alpine:${ALPINE_VERSION}

COPY --from=builder /build/db/bin/migrator .
COPY --from=builder  /build/db/migrations ./migrations

ENTRYPOINT ["./migrator"]
