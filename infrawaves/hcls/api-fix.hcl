job "api" {
  datacenters = ["prod-e2b-dc"]
  node_pool   = "api"
  priority    = 90

  group "api-service" {
    constraint {
      attribute = "${meta.role}"
      value     = "api"
    }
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
        POSTGRES_CONNECTION_STRING = "postgresql://e2b:Galaxy123@192.168.161.240:5432/e2b-prod?sslmode=disable"
      }

      config {
        image = "mp-bp-cn-shanghai.cr.volces.com/e2b/db-migrator:latest"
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
        NODE_ID                        = "${node.unique.id}"
        ORCHESTRATOR_PORT              = "9090"
        TEMPLATE_MANAGER_HOST          = "192.168.162.3:9093"

        POSTGRES_CONNECTION_STRING     = "postgresql://e2b:Galaxy123@192.168.161.240:5432/e2b-prod?sslmode=disable"
        SUPABASE_JWT_SECRETS           = "e2b-dev-jwt-secret-change-in-production"
        CLICKHOUSE_CONNECTION_STRING   = "clickhouse://default:@192.168.162.4:9000/prod_e2b_clickhouse"

        REDIS_URL                      = "192.168.161.254:6379"
        REDIS_CLUSTER_URL              = ""

        ENVIRONMENT                    = "dev"
        ADMIN_TOKEN                    = "dev-admin-token-change-in-production"
        SANDBOX_ACCESS_TOKEN_HASH_SEED = "dev-random-seed-change-in-production"

        NOMAD_TOKEN                    = "51723157-ab3e-d674-23e9-9aaeb5081c35"

        POSTHOG_API_KEY                = ""
        ANALYTICS_COLLECTOR_HOST       = ""
        ANALYTICS_COLLECTOR_API_TOKEN  = ""
        OTEL_TRACING_PRINT             = "false"
        LOGS_COLLECTOR_ADDRESS         = "http://localhost:19095"
        OTEL_COLLECTOR_GRPC_ENDPOINT   = "localhost:4317"

        DNS_PORT                       = "53"
        LOCAL_CLUSTER_ENDPOINT         = "192.168.162.4:3001"
        LOCAL_CLUSTER_TOKEN            = "local-token"
        LOCAL_CLUSTER_SANDBOX_PROXY_DOMAIN = "192.168.162.4.nip.io:3002"
        
        TEMPLATE_BUCKET_NAME           = "e2b-template-production"
        STORAGE_PROVIDER               = "AWSBucket"
        AWS_ENDPOINT_URL               = "https://tos-s3-cn-shanghai.ivolces.com"
        AWS_REGION                     = "cn-shanghai"
        AWS_ACCESS_KEY_ID              = "AKLTOWU2NjIzNzA2MTRhNDZhMThhYjNhMTEzMzljODdhY2Y"
        AWS_SECRET_ACCESS_KEY          = "TWpGak9EbG1ZakJoTVRNMU5HWm1NamszTVRCa05URXdPR1ZpWm1Zd01qSQ=="
      }

      config {
        network_mode = "host"
        image        = "mp-bp-cn-shanghai.cr.volces.com/e2b/api-domain:latest"
        ports        = ["api"]
        args         = [
          "--port", "3000",
        ]
      }
    }
  }
}

