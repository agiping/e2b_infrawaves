datacenter = "e2b-dc"     
name       = "nomad-sandbox-node"
region     = "global"     
bind_addr  = "0.0.0.0"

advertise {
  http = "10.128.45.198"
  rpc  = "10.128.45.198"
  serf = "10.128.45.198"
}

leave_on_interrupt = true
leave_on_terminate = true

client {
  enabled = true
  node_pool = "default"
  meta {
    "node_pool" = "default"
    "role" = "orchestrator"
  }
  max_kill_timeout = "24h"
  servers = ["10.128.115.117:4647"]  # server 的 IP
}

plugin "raw_exec" {
  config {
    enabled = true
  }
}



plugin_dir = "/opt/nomad/plugins"

plugin "docker" {
  config {
    volumes {
      enabled = true
    }
    auth {
      config = "/root/docker/config.json"
    }
  }
}

log_level = "DEBUG"
log_json = true

telemetry {
  collection_interval = "5s"
  disable_hostname = true
  prometheus_metrics = true
  publish_allocation_metrics = true
  publish_node_metrics = true
}

acl {
  enabled = true
}

limits {
  http_max_conns_per_client = 80
  rpc_max_conns_per_client = 80
}

consul {
  address = "127.0.0.1:8500"
  allow_unauthenticated = false
  token = "d0ba2421-2e78-a365-13d7-14110c2e1990"
}
