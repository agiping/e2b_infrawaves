variable "memory_mb" {
  type    = number
  default = 1024 // 增加内存限制，确保足够的资源
}

variable "cpu_count" {
  type    = number
  default = 2 // 增加CPU限制
}

variable "memory_mb_max" {
  type    = number
  default = 5120 // memory_mb * 1.5 的预计算值
}


job "otel-collector" {
  type      = "system"
  node_pool = "all"

  priority = 95

  group "otel-collector" {

    // Try to restart the task indefinitely
    // Tries to restart every 5 seconds
    restart {
      interval = "5s"
      attempts = 1
      delay    = "5s"
      mode     = "delay"
    }

    network {
      port "health" {
        to = 13133
      }

      port "metrics" {
        to = 8888
      }

      # Receivers
      port "grpc" {
        to = 4317
      }

      port "http" {
        to = 4318
      }
    }

    service {
      name = "otel-collector"
      port = "grpc"
      tags = ["grpc"]

      check {
        type     = "http"
        name     = "health"
        path     = "/health"
        interval = "20s"
        timeout  = "5s"
        port     = 13133
      }
    }

    task "start-collector" {
      driver = "docker"

      config {
        network_mode = "host"
        image        = "mp-bp-cn-shanghai.cr.volces.com/e2b/otel-collector-test"

        volumes = [
          "local/config:/config",
          "/:/hostfs:ro",
        ]
        args = [
          "--config=local/config/otel-collector-config.yaml",
        ]

        ports = [
          "metrics",
          "grpc",
          "health",
          "http",
        ]
      }

      resources {
        memory_max = var.memory_mb_max
        memory     = var.memory_mb
        cpu        = var.cpu_count * 1000 // HCL 支持整数乘法
      }

      env {
        NODE_ID = "${node.unique.name}" // 修正了这里的插值语法
      }

      template {
        data        = <<EOF
receivers:
  otlp:
    protocols:
      grpc:
        endpoint: 0.0.0.0:4317
        max_recv_msg_size_mib: 100
        read_buffer_size: 10943040
        max_concurrent_streams: 200
        write_buffer_size: 10943040
      http:
        endpoint: 0.0.0.0:4318

  prometheus:
    config:
      scrape_configs:
        - job_name: nomad
          scrape_interval: 15s
          scrape_timeout: 5s
          metrics_path: '/v1/metrics'
          static_configs:
            - targets: ['localhost:4646']
          params:
            format: ['prometheus']

  hostmetrics:
    # root_path: /hostfs
    collection_interval: 30s
    scrapers:
      cpu:
        metrics:
          system.cpu.time:
            enabled: false
          system.cpu.utilization:
            enabled: false
          system.cpu.logical.count:
            enabled: true
          system.cpu.physical.count:
            enabled: true

      load:
        metrics:
          system.cpu.load_average.1m:
            enabled: true
          system.cpu.load_average.5m:
            enabled: true
          system.cpu.load_average.15m:
            enabled: false

      # Scraping traffic going in/out of network interfaces
      network:
        metrics:
          system.network.connections:
            enabled: false
          system.network.dropped:
            enabled: false
          system.network.errors:
            enabled: false
          system.network.io:
              enabled: true
          system.network.packets:
            enabled: false

      # Scraping only total memory (memory limit) and available memory to reduce cardinality
      memory:
        metrics:
          system.linux.memory.dirty:
            enabled: false
          system.linux.memory.available: # free memory
            enabled: true
          system.memory.limit: # total memory
            enabled: true
          system.memory.page_size:
            enabled: false
          system.memory.usage:
            enabled: true  # 启用内存使用量指标
          system.memory.utilization:
            enabled: true  # 启用内存利用率指标，便于监控内存压力

          # Huge pages metrics added as part of temporal patch
          # https://github.com/e2b-dev/opentelemetry-collector-contrib/pull/1
          # 原配置（不支持的指标）
          # system.linux.memory.huge_pages.free:
          #   enabled: true
          # system.linux.memory.huge_pages.page_size:
          #   enabled: true
          # system.linux.memory.huge_pages.reserved:
          #   enabled: true
          # system.linux.memory.huge_pages.surplus:
          #   enabled: true
          # system.linux.memory.huge_pages.total:
          #   enabled: true

          # 新配置（注释说明）
          # Huge pages metrics are not supported in the current version of memoryscraper

      #  filter not needed stuff (mode, type)
      #  filter /dev/loop*, maybe check fo other that are polluting

      filesystem:
        metrics:
          system.filesystem.inodes.usage:
            enabled: false
          system.filesystem.usage:
            enabled: true

processors:
  batch:
    timeout: 5s

  batch/clickhouse:
    timeout: 5s
    send_batch_size: 50000

  filter/drop_by_device:
    error_mode: ignore
    metrics:
      datapoint:
        # Drop system.network.io for veth-* or docker* interfaces
        - 'metric.name == "system.network.io" and IsMatch(attributes["device"], "^(veth-.*|docker.*|lo)$")'
        # Drop system.filesystem.usage for loop devices
        - 'metric.name == "system.filesystem.usage" and IsMatch(attributes["device"], "^/dev/loop.*$")'

  attributes/strip_fs_labels:
    include:
      match_type: strict
      metric_names: [system.filesystem.usage]
    actions:
      - action: delete
        key: mode
      - action: delete
        key: type
      - action: delete
        key: mountpoint

  attributes/host_metrics_node:
    actions:
      - key: node.id
        value: $${NODE_ID}
        action: insert

  # keep only metrics that are used
  filter/otlp:
    # https://github.com/open-telemetry/opentelemetry-collector-contrib/tree/main/processor/filterprocessor
    metrics:
      include:
        match_type: regexp
        metric_names:
          - "orchestrator.*"
          - "template.*"
          - "api.*"
          - "db.sql.connection.*"
          - "vault.*"
          - "client_proxy.*"
          - "Click*"
          - "otelcol.*"
          - "pgxpool.*"
          - "e2b.*"

  filter/prometheus:
    metrics:
      include:
        match_type: strict
        metric_names:
          - "nomad_client.host_cpu_total_percent"
          - "nomad_client_host_cpu_idle"
          - "nomad_client_host_disk_available"
          - "nomad_client_host_disk_size"
          - "nomad_client_host_memory_available"
          - "nomad_client_host_memory_total"
          - "nomad_client_allocs_memory_usage"
          - "nomad_client_allocs_memory_allocated"
          - "nomad_client_allocs_cpu_total_ticks"
          - "nomad_client_allocs_cpu_allocated"

  metricstransform:
    # https://github.com/open-telemetry/opentelemetry-collector-contrib/tree/main/processor/metricstransformprocessor
    transforms:
      - include: "nomad_client_host_cpu_idle"
        match_type: strict
        action: update
        operations:
          - action: aggregate_labels
            aggregation_type: sum
            label_set: [instance, node_id, node_status, node_pool]

  resourcedetection:
    # https://github.com/open-telemetry/opentelemetry-collector-contrib/tree/main/processor/resourcedetectionprocessor
    detectors: [system]
    override: true
    system:
      hostname_sources: [os]

  transform/set-name:
    metric_statements:
      - delete_key(datapoint.attributes, "instance")
      - delete_key(datapoint.attributes, "node_id")
      - delete_key(datapoint.attributes, "node_scheduling_eligibility")
      - delete_key(datapoint.attributes, "node_class")
      - delete_key(datapoint.attributes, "node_status")
      - delete_key(datapoint.attributes, "service_name")
      - set(datapoint.attributes["service.instance.id"], resource.attributes["host.name"])  # 使用通用的主机名属性

  filter/rpc_duration_only:
    metrics:
      include:
        match_type: regexp
        # Include info about grpc server endpoint durations - used for monitoring request times
        metric_names:
          - "rpc.server.duration.*"
  resource/remove_instance:
    attributes:
      - action: delete
        key: service.instance.id

extensions:
  health_check:
    endpoint: 0.0.0.0:13133

exporters:
  debug:
    verbosity: detailed
  clickhouse:
    endpoint: "tcp://192.168.162.4:9000"
    database: "prod_e2b_clickhouse"
    username: "default"
    password: ""
    # create_schema: false
    # async_insert: true
    tls:
      insecure: true
    timeout: 30s
    # metrics_tables:
    #   gauge:
    #     name: "metrics_gauge"
    #   sum:
    #     name: "metrics_sum"

service:
  telemetry:
    logs:
      level: info
    metrics:
      readers:
        - pull:
            exporter:
              prometheus:
                host: 0.0.0.0
                port: 8888
        - periodic:
            exporter:
              otlp:
                protocol: grpc
                insecure: true
                endpoint: localhost:4317
  extensions:
    - health_check
  pipelines:
    metrics:
      receivers:
        - otlp
      processors: [filter/otlp, resourcedetection, transform/set-name, batch]
      exporters:
        - clickhouse
    metrics/prometheus:
      receivers:
        - prometheus
      processors: [filter/prometheus, metricstransform, resourcedetection, transform/set-name, batch]
      exporters:
        - clickhouse
    metrics/rpc_only:
      receivers:
        - otlp
      processors: [filter/rpc_duration_only, resource/remove_instance, resourcedetection, transform/set-name, batch]
      exporters:
        - clickhouse
    metrics/host:
      receivers:
        - hostmetrics
      processors: [filter/drop_by_device, attributes/strip_fs_labels, attributes/host_metrics_node, batch]
      exporters:
        - clickhouse
    metrics/external:
      receivers:  [otlp]
      processors: [batch/clickhouse]
      exporters:  [clickhouse]
    traces:
      receivers:
        - otlp
      processors: [batch]
      exporters:
        - debug
    logs:
      receivers:
        - otlp
      processors: [batch]
      exporters:
        - debug
EOF
        destination = "local/config/otel-collector-config.yaml"
      }
    }
  }
}
