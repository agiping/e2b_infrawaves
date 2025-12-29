job "orchestrator" {
  type = "system"
  node_pool = "default"

  priority = 90

  group "client-orchestrator" {
   constraint {
      attribute = "${meta.role}"
      value     = "orchestrator"
   }
   network {
      port "grpc" {
        static = 9090
      }
      port "proxy" {
        static = 5007
      }
    }
    service {
      name = "orchestrator"
      port = "grpc"

      check {
        type         = "grpc"
        name         = "health"
        interval     = "20s"
        timeout      = "5s"
        grpc_use_tls = false
        port         = "grpc"
      }
    }

    service {
      name = "orchestrator-proxy"
      port = "proxy"
    }

    task "start" {
      driver = "raw_exec"

      restart {
        attempts = 0
      }

      resources {
        memory     = 10240
        cpu        = 20
      }

      env {
        NODE_ID                      = "${NOMAD_ALLOC_ID}"
        CONSUL_TOKEN                 = "1ff2ddd2-0691-2449-6933-86cbdfa1dadb"
        OTEL_TRACING_PRINT           = "false"
        LOGS_COLLECTOR_ADDRESS       = "http://localhost:19095"
        ENVIRONMENT                  = "dev"
        ENVD_TIMEOUT                 = ""
        TEMPLATE_BUCKET_NAME         = "e2b-template-production"
        STORAGE_PROVIDER             = "AWSBucket"
        AWS_ENDPOINT_URL             = "https://tos-s3-cn-shanghai.ivolces.com"
        AWS_REGION                   = "cn-shanghai"
        AWS_ACCESS_KEY_ID            = "AKLTOWU2NjIzNzA2MTRhNDZhMThhYjNhMTEzMzljODdhY2Y"
        AWS_SECRET_ACCESS_KEY        = "TWpGak9EbG1ZakJoTVRNMU5HWm1NamszTVRCa05URXdPR1ZpWm1Zd01qSQ=="
        AWS_S3_FORCE_PATH_STYLE      = "true"
        OTEL_COLLECTOR_GRPC_ENDPOINT = "localhost:4317"
        ALLOW_SANDBOX_INTERNET       = "true"
        SHARED_CHUNK_CACHE_PATH      = ""
        CLICKHOUSE_CONNECTION_STRING = "clickhouse://default:@clickhouse.service.consul:9000/prod_e2b_clickhouse"
        REDIS_URL                    = "192.168.161.254:6379"
        REDIS_CLUSTER_URL            = ""
        GRPC_PORT                    = "9090"
        PROXY_PORT                   = "5007"
        LOG_LEVEL                    = "debug"
        GIN_MODE                     = "release"
        LAUNCH_DARKLY_API_KEY        = ""
        LAUNCH_DARKLY_ENABLE         = "false"
        SANDBOX_HYPERLOOP_PROXY_PORT = "5011"

      }

      config {
        command = "/opt/orchestrator/orchestrator"
      }
    }
  }
}
