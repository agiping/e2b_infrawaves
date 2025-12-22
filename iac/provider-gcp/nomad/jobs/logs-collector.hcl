job "logs-collector" {
  type        = "system"
  node_pool    = "all"

  priority = 85

  group "logs-collector" {
    // Try to restart the task indefinitely
    // Tries to restart every 5 seconds
    restart {
      interval         = "5s"
      attempts         = 1
      delay            = "5s"
      mode             = "delay"
    }

    network {
      port "health" {
        to = "9096"
      }
      port "logs" {
        # Changed port from 9095 to 19095 to avoid conflict
        to = "19095"
      }
    }

    service {
      name = "logs-collector"
      port = "logs"
      tags = [
        "logs",
        "health",
      ]

      check {
        type     = "http"
        name     = "health"
        path     = "${logs_health_path}"
        interval = "20s"
        timeout  = "5s"
        port     = "9096"
      }
    }

    task "start-collector" {
      driver = "docker"

      config {
        network_mode = "host"
        image        = "bp-docker-io-cn-shanghai.cr.volces.com/timberio/vector:0.34.X-alpine"
        security_opt = ["seccomp=unconfined"]
      }

      env {
        VECTOR_CONFIG          = "local/vector.toml"
        VECTOR_REQUIRE_HEALTHY = "true"
        VECTOR_LOG             = "warn"
      }

      resources {
        memory_max = 8192
        memory     = 4096
        cpu        = 500
      }

      template {
        destination   = "local/vector.toml"
        change_mode   = "signal"
        change_signal = "SIGHUP"
        # overriding the delimiters to [[ ]] to avoid conflicts with Vector's native templating, which also uses {{ }}
        left_delimiter  = "[["
        right_delimiter = "]]"
        data            = <<EOH
data_dir = "alloc/data/vector/"

[api]
enabled = true
address = "0.0.0.0:9096"

[sources.http_server]
type = "http_server"
# Changed port from 9095 to 19095 to avoid conflict
address = "0.0.0.0:19095"
encoding = "ndjson"
path_key = "_path"

[transforms.add_source_http_server]
type = "remap"
inputs = ["http_server"]
source = """
del(."_path")
.sandboxID = .instanceID
.timestamp = parse_timestamp(.timestamp, format: "%+") ?? now()
# Normalize keys
if exists(.sandbox_id) {
  .sandboxID = .sandbox_id
}
if exists(.build_id) {
  .buildID = .build_id
}
if exists(.env_id) {
  .envID = .env_id
}
if exists(.team_id) {
  .teamID = .team_id
}
if exists(."template.id") {
  .templateID = ."template.id"
  del(."template.id")
}
if exists(."sandbox.id") {
  .sandboxID = ."sandbox.id"
  del(."sandbox.id")
}
if exists(."build.id") {
  .buildID = ."build.id"
  del(."build.id")
}
if exists(."env.id") {
  .envID = ."env.id"
  del(."env.id")
}
if exists(."team.id") {
  .teamID = ."team.id"
  del(."team.id")
}

# Apply defaults if not already set
if !exists(.envID) {
  .envID = "unknown"
}
if !exists(.category) {
  .category = "default"
}
if !exists(.teamID) {
  .teamID = "unknown"
}
if !exists(.sandboxID) {
  .sandboxID = "unknown"
}
if !exists(.buildID) {
  .buildID = "unknown"
}
if !exists(.service) {
  .service = "envd"
}
"""

[transforms.internal_routing]
type = "route"
inputs = [ "add_source_http_server" ]

[transforms.internal_routing.route]
internal = '.internal == true'

[transforms.remove_internal]
type = "remap"
inputs = [ "internal_routing._unmatched" ]
source = '''
del(.internal)
'''

# Enable debugging of logs to the console
# [sinks.console_loki]
# type = "console"
# inputs = ["remove_internal"]
# encoding.codec = "json"

[sinks.local_loki_logs]
type = "loki"
inputs = [ "remove_internal" ]
endpoint = "http://localhost:3100"
encoding.codec = "json"
# This is recommended behavior for Loki 2.4.0 and newer and is default in Vector 0.39.0 and newer
# https://vector.dev/docs/reference/configuration/sinks/loki/#out_of_order_action
# https://vector.dev/releases/0.39.0/
out_of_order_action = "accept"
# Disable the healthcheck to allow Vector to start even if Loki is temporarily unavailable.
healthcheck.enabled = false

[sinks.local_loki_logs.labels]
source = "logs-collector"
service = "{{ service }}"
teamID = "{{ teamID }}"
envID = "{{ envID }}"
buildID = "{{ buildID }}"
sandboxID = "{{ sandboxID }}"
category = "{{ category }}"

# The entire grafana sink block below is commented out for debugging.
# %{ if trimspace(grafana_logs_endpoint) != "" && trimspace(grafana_logs_user) != "" && trimspace(grafana_api_key) != "" }
# [sinks.grafana]
# type = "loki"
# inputs = [ "internal_routing.internal" ]
# endpoint = "${grafana_logs_endpoint}"
# encoding.codec = "json"
# auth.strategy = "basic"
# auth.user = "${grafana_logs_user}"
# auth.password = "${grafana_api_key}"
# # This is recommended behavior for Loki 2.4.0 and newer and is default in Vector 0.39.0 and newer
# # https://vector.dev/docs/reference/configuration/sinks/loki/#out_of_order_action
# # https://vector.dev/releases/0.39.0/
# out_of_order_action = "accept"
#
# [sinks.grafana.labels]
# source = "logs-collector"
# service = "{{ service }}"
# teamID = "{{ teamID }}"
# envID = "{{ envID }}"
# sandboxID = "{{ sandboxID }}"
# %{ endif }
# Note: The above variables (grafana_logs_endpoint, grafana_logs_user, grafana_api_key) are
# passed from Terraform but not used when Grafana sink is disabled. Vector will warn about
# unused environment variables, but this is expected and safe to ignore.
        EOH
      }
    }
  }
}
