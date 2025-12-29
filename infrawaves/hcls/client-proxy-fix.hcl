job "client-proxy" {
  datacenters = ["prod-e2b-dc"]
  type        = "service"
  node_pool   = "api"
  priority    = 80

  group "client-proxy" {
    constraint {
      attribute = "${meta.role}"
      value     = "api"
    }

    count = 1
    restart {
      attempts = 2
      interval = "10m"
      delay    = "10s"
      mode     = "fail"
    }

    network {
      port "edge-api" {
        static = 3001
      }
      port "proxy" {
        static = 3002
      }
    }

    service {
      name = "edge-api"
      port = "edge-api"
      check {
        type     = "http"
        name     = "health"
        path     = "/health"
        interval = "10s"
        timeout  = "3s"
        port     = "edge-api"
      }
    }

    service {
      name = "proxy"
      port = "proxy"
      check {
        type     = "http"
        name     = "health"
        path     = "/health/traffic"
        interval = "10s"
        timeout  = "3s"
        port     = "edge-api"
      }
    }

    task "start" {
      driver = "docker"

      resources {
        memory = 512
        cpu    = 500
      }

      env {
        NODE_ID = "${node.unique.id}"
        NODE_IP = "${attr.unique.network.ip-address}"
        EDGE_PORT         = "3001"
        EDGE_SECRET       = "local-token"
        PROXY_PORT        = "3002"
        ORCHESTRATOR_PORT = "9093"

        SD_ORCHESTRATOR_PROVIDER                    = "DNS"
        SD_ORCHESTRATOR_DNS_RESOLVER_ADDRESS        = "127.0.0.1:8600" // Use Consul's DNS port
        SD_ORCHESTRATOR_DNS_QUERY                   = "template-manager.service.consul"

        SD_EDGE_PROVIDER                            = "DNS"
        SD_EDGE_DNS_RESOLVER_ADDRESS                = "127.0.0.1:8600" // Use Consul's DNS port
        SD_EDGE_DNS_QUERY                           = "edge-api.service.consul"

        ENVIRONMENT = "dev"
        REDIS_URL         = "192.168.161.254:6379"
        REDIS_CLUSTER_URL = ""
        OTEL_COLLECTOR_GRPC_ENDPOINT = "localhost:4317"
        LOGS_COLLECTOR_ADDRESS       = "http://localhost:19095"
        LOKI_URL                     = ""
      }

      config {
        network_mode = "host"
        image        = "mp-bp-cn-shanghai.cr.volces.com/e2b/client-proxy:latest"
        ports        = ["edge-api", "proxy"]
      }
    }
  }
}

