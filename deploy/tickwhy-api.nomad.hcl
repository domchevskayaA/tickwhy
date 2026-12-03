# Tickwhy backend (FastAPI) — production, public via Traefik External / Cloudflare Tunnel.
# https://tickwhy.app/api/*
#
#   nomad job run -var image_tag=<git-sha that passed staging> deploy/tickwhy-api.nomad.hcl

variable "image_tag" {
  type        = string
  description = "Git SHA tag of docker.0xhub.sh/tickwhy-api (the one that passed staging)"
}

job "tickwhy-api" {
  region      = "houston"
  namespace   = "tickwhy"
  datacenters = ["hostinger", "office"]
  type        = "service"
  node_pool   = "all"

  group "api" {
    # Exactly one: the cache, rate limiters and AI usage limits live in memory.
    # Scaling out would multiply the AI spend limits and split the cache.
    count = 1

    network {
      port "http" {
        to = 8000
      }
    }

    service {
      name     = "tickwhy-api"
      port     = "http"
      provider = "consul"

      tags = [
        "traefik-external.enable=true",
        "traefik-external.http.routers.tickwhy-api.rule=Host(`tickwhy.app`) && PathPrefix(`/api`)",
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
        CORS_ORIGINS       = "[\"https://tickwhy.app\"]"
        LANGSMITH_TRACING  = "true"
        LANGSMITH_PROJECT  = "tickwhy"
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
