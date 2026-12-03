# Tickwhy backend (FastAPI) — staging, internal only (Tailscale + auth-gateway).
# https://tickwhy-staging.0xhub.sh/api/*
#
#   nomad job run -var image_tag=<git-sha> deploy/tickwhy-api-staging.nomad.hcl

variable "image_tag" {
  type        = string
  description = "Git SHA tag of docker.0xhub.sh/tickwhy-api"
}

job "tickwhy-api-staging" {
  region      = "houston"
  namespace   = "tickwhy"
  datacenters = ["hostinger", "office"]
  type        = "service"
  node_pool   = "all"

  group "api" {
    # Exactly one: the cache, rate limiters and AI usage limits live in memory.
    count = 1

    network {
      port "http" {
        to = 8000
      }
    }

    service {
      name     = "tickwhy-api-staging"
      port     = "http"
      provider = "consul"

      tags = [
        "traefik-internal.enable=true",
        "traefik-internal.http.routers.tickwhy-api-staging.rule=Host(`tickwhy-staging.0xhub.sh`) && PathPrefix(`/api`)",
      ]

      check {
        type     = "http"
        path     = "/api/health"
        interval = "10s"
        timeout  = "2s"

        check_restart {
          limit = 3
          grace = "30s"
        }
      }
    }

    task "api" {
      driver = "docker"

      config {
        image = "docker.0xhub.sh/tickwhy-api:${var.image_tag}"
        ports = ["http"]
      }

      # API keys from Vault (kv/apps/tickwhy/backend): every key stored there
      # becomes an environment variable.
      vault {
        role = "app-tickwhy"
      }

      template {
        data        = <<-EOF
          {{ with secret "kv/data/apps/tickwhy/backend" }}{{ range $k, $v := .Data.data }}{{ $k }}={{ $v }}
          {{ end }}{{ end }}
        EOF
        destination = "secrets/app.env"
        env         = true
      }

      env {
        PORT               = "${NOMAD_PORT_http}"
        CORS_ORIGINS       = "[\"https://tickwhy-staging.0xhub.sh\"]"
        LANGSMITH_TRACING  = "true"
        LANGSMITH_PROJECT  = "tickwhy-staging"
        LANGSMITH_ENDPOINT = "https://eu.api.smith.langchain.com"
      }

      resources {
        cpu        = 500
        memory     = 384
        memory_max = 1024
      }
    }
  }
}
