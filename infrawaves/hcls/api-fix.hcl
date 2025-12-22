job "api" {
  datacenters = ["e2b-dc"]
  node_pool   = "api-cluster"
  priority    = 90

  group "api-service" {
    count = 1

    restart {
      interval = "5s"
      attempts = 1
      delay    = "5s"
      mode     = "delay"
    }

    network {
      port "api" {
        static = 3000
      }
    }

    service {
      name = "api"
      port = "api"
      task = "start"

      check {
        type     = "http"
        name     = "health"
        path     = "/health"
        interval = "10s"
        timeout  = "3s"
        port     = "api"
      }
    }

    task "db-migrator" {
      driver = "docker"

      env {
        POSTGRES_CONNECTION_STRING = "postgresql://e2b:Galaxy123@10.128.115.165:5432/e2b-dev?sslmode=disable"
      }

      config {
        image = "mp-bp-cn-shanghai.cr.volces.com/e2b/db-migrator:latest"
        # CRITICAL: Removed hardcoded dns_servers to allow Consul service discovery
      }

      resources {
        cpu    = 250
        memory = 128
      }

      lifecycle {
        hook    = "prestart"
        sidecar = false
      }
    }

    task "start" {
      driver       = "docker"
      kill_timeout = "30s"
      kill_signal  = "SIGTERM"

      resources {
        memory = 2048
        cpu    = 2000
      }

      env {
        # FIX: Use Nomad interpolation to get the node ID dynamically
        NODE_ID                        = "${node.unique.id}"
        ORCHESTRATOR_PORT              = "9090"
        TEMPLATE_MANAGER_HOST          = "template-manager.service.consul:9093"

        POSTGRES_CONNECTION_STRING     = "postgresql://e2b:Galaxy123@10.128.115.165:5432/e2b-dev?sslmode=disable"
        SUPABASE_JWT_SECRETS           = "e2b-dev-jwt-secret-change-in-production"
        CLICKHOUSE_CONNECTION_STRING   = "http://clickhouse.service.consul:8123"

        REDIS_URL                      = "10.128.115.119:6379"
        REDIS_CLUSTER_URL              = ""

        ENVIRONMENT                    = "dev"
        ADMIN_TOKEN                    = "dev-admin-token-change-in-production"
        SANDBOX_ACCESS_TOKEN_HASH_SEED = "dev-random-seed-change-in-production"

        NOMAD_TOKEN                    = "e4f1a33e-060a-bfef-7cf1-1189ee2e4ede"

        POSTHOG_API_KEY                = ""
        ANALYTICS_COLLECTOR_HOST       = ""
        ANALYTICS_COLLECTOR_API_TOKEN  = ""
        OTEL_TRACING_PRINT             = "false"
        LOGS_COLLECTOR_ADDRESS         = "http://localhost:19095"
        OTEL_COLLECTOR_GRPC_ENDPOINT   = "localhost:4317"

        DNS_PORT                       = "53"
        LOCAL_CLUSTER_ENDPOINT         = "10.128.115.118:3001"
        LOCAL_CLUSTER_TOKEN            = "local-token"
        LOCAL_CLUSTER_SANDBOX_PROXY_DOMAIN = "10.128.115.118.nip.io:3002"
        
        # CRITICAL FIX: Replace "skip" with the actual name of your object storage bucket for sandbox templates.
        TEMPLATE_BUCKET_NAME           = "e2b-template-production"
        STORAGE_PROVIDER               = "AWSBucket"
        AWS_ENDPOINT_URL               = "https://tos-s3-cn-shanghai.ivolces.com"
        AWS_REGION                     = "cn-shanghai"
        AWS_ACCESS_KEY_ID              = "AKLTOWU2NjIzNzA2MTRhNDZhMThhYjNhMTEzMzljODdhY2Y"
        AWS_SECRET_ACCESS_KEY          = "TWpGak9EbG1ZakJoTVRNMU5HWm1NamszTVRCa05URXdPR1ZpWm1Zd01qSQ=="
      }

      config {
        network_mode = "host"
        image        = "mp-bp-cn-shanghai.cr.volces.com/e2b/api:latest"
        ports        = ["api"]
        # CRITICAL: Removed hardcoded dns_servers to allow Consul service discovery
        args         = [
          "--port", "3000",
        ]
      }
    }
  }
}

