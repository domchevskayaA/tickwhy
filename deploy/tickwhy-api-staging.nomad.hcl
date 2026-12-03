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
    # One copy is enough for staging. State is shared through Postgres, as in
    # production, so this could be raised without changing any limits.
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

      # Same Postgres as production (there is no staging database), but its own
      # schema, so staging never shares cache entries or usage counts with prod.
      template {
        data        = <<-EOF
          {{ with secret "kv/data/apps/tickwhy/prod/postgres/dsn" }}DATABASE_URL={{ .Data.data.dsn }}{{ end }}
        EOF
        destination = "secrets/db.env"
        env         = true
      }

      env {
        PORT               = "${NOMAD_PORT_http}"
        DATABASE_SCHEMA    = "staging"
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
