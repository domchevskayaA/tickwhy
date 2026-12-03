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
    # Two copies for resilience. The cache, rate limiters and AI usage limits
    # live in memory, per copy, so the limits in `env` below are split between
    # them. If you change `count`, rescale those limits to keep the same totals.
    count = 2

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
        # tickwhy.app calls the API on the same origin; the Vercel copy of the
        # frontend calls it cross-origin.
        CORS_ORIGINS       = "[\"https://tickwhy.app\", \"https://tickwhy.vercel.app\"]"

        # Per-copy limits = site-wide totals / count (2), so the free-tier data
        # limits and the daily AI cap stay the same as with one copy.
        FINNHUB_RATE_PER_MIN    = "30"  # Finnhub free tier: 60/min in total
        TWELVEDATA_RATE_PER_MIN = "4"   # Twelve Data free tier: 8/min in total
        ANALYZE_LIMIT_PER_DAY   = "50"  # 100 AI analyses/day in total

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
