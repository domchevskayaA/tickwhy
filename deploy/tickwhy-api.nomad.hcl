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
    # Two copies for resilience. They share the cache, the data-provider rate
    # limiters and the AI usage limits through Postgres (DATABASE_URL below), so
    # the limits apply to the whole site however many copies run.
    count = 2

    # Replace one copy at a time; if the new version doesn't become healthy,
    # roll back to the last working one automatically.
    update {
      max_parallel     = 1
      min_healthy_time = "10s"
      healthy_deadline = "3m"
      auto_revert      = true
    }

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

      # Postgres for the state the copies share (tables are created on startup).
      template {
        data        = <<-EOF
          {{ with secret "kv/data/apps/tickwhy/prod/postgres/dsn" }}DATABASE_URL={{ .Data.data.dsn }}{{ end }}
        EOF
        destination = "secrets/db.env"
        env         = true
      }

      env {
        PORT               = "${NOMAD_PORT_http}"
        # tickwhy.app calls the API on the same origin; the Vercel copy of the
        # frontend calls it cross-origin.
        CORS_ORIGINS       = "[\"https://tickwhy.app\", \"https://tickwhy.vercel.app\"]"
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
