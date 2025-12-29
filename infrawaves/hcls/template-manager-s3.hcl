job "template-manager" {
  datacenters = ["prod-e2b-dc"]
  type = "service"
  node_pool  = "build"
  priority = 70


  group "template-manager" {
    constraint {
      attribute = "${meta.role}"
      value     = "template-manager"
    }
    restart {
      interval         = "5s"
      attempts         = 1
      delay            = "5s"
      mode             = "delay"
    }

    network {
      port "template-manager" {
        static = "9093"
      }
    }

    service {
      name = "template-manager"
      port = "9093"

      check {
        type         = "grpc"
        name         = "health"
        interval     = "20s"
        timeout      = "5s"
        grpc_use_tls = false
        port         = "9093"
      }
    }

    task "start" {
      driver = "raw_exec"

     kill_timeout      = "10m"

      kill_signal  = "SIGTERM"

      resources {
        memory     = 20480
        cpu        = 256
      }

      env {
        NODE_ID                       = "${NOMAD_ALLOC_ID}"
        CONSUL_TOKEN                  = "1ff2ddd2-0691-2449-6933-86cbdfa1dadb"
        API_SECRET                    = ""
        OTEL_TRACING_PRINT            = "false"
        ENVIRONMENT                   = "dev"
        PROXY_PORT                    = "9091"
        TEMPLATE_BUCKET_NAME          = "e2b-template-production"
        STORAGE_PROVIDER              = "AWSBucket"
        BUILD_CACHE_BUCKET_NAME       = "e2b-build-cache"
        AWS_ENDPOINT_URL              = "https://tos-s3-cn-shanghai.ivolces.com"
        AWS_REGION                    = "cn-shanghai"
        AWS_ACCESS_KEY_ID             = "AKLTOWU2NjIzNzA2MTRhNDZhMThhYjNhMTEzMzljODdhY2Y"
        AWS_SECRET_ACCESS_KEY         = "TWpGak9EbG1ZakJoTVRNMU5HWm1NamszTVRCa05URXdPR1ZpWm1Zd01qSQ=="
        AWS_S3_FORCE_PATH_STYLE       = "true"
        OTEL_COLLECTOR_GRPC_ENDPOINT  = "localhost:4317"
        LOGS_COLLECTOR_ADDRESS        = "http://localhost:19095"
        ORCHESTRATOR_SERVICES         = "template-manager"
        SHARED_CHUNK_CACHE_PATH       = ""
        CLICKHOUSE_CONNECTION_STRING  = "clickhouse://default:@clickhouse.service.consul:9000/prod_e2b_clickhouse"
        DOCKERHUB_REMOTE_REPOSITORY_URL  = ""
        ARTIFACTS_REGISTRY_PROVIDER   = "Local"
        GRPC_PORT                     = "9093"
        GIN_MODE                      = "release"
        LAUNCH_DARKLY_ENABLE          = "false"

      }

      config {
        command = "/opt/template-manager/template-manager"
      }
    }
  }
}
