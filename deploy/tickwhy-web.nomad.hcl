# Tickwhy frontend (Next.js) — production, public via Traefik External / Cloudflare Tunnel.
# https://tickwhy.app
#
#   nomad job run -var image_tag=<git-sha that passed staging> deploy/tickwhy-web.nomad.hcl

variable "image_tag" {
  type        = string
  description = "Git SHA tag of docker.0xhub.sh/tickwhy-web (the one that passed staging)"
}

job "tickwhy-web" {
  region      = "houston"
  namespace   = "tickwhy"
  datacenters = ["hostinger", "office"]
  type        = "service"
  node_pool   = "all"

  group "web" {
    # Stateless and customer-facing: two copies for resilience.
    count = 2

    network {
      port "http" {
        to = 3000
      }
    }

    service {
      name     = "tickwhy-web"
      port     = "http"
      provider = "consul"

      tags = [
        "traefik-external.enable=true",
        # Everything except /api/* (the API router's rule is longer, so it wins for /api).
        "traefik-external.http.routers.tickwhy-web.rule=Host(`tickwhy.app`)",
      ]

      check {
        type     = "http"
        path     = "/"
        interval = "10s"
        timeout  = "2s"
      }
    }

    task "web" {
      driver = "docker"

      config {
        image = "docker.0xhub.sh/tickwhy-web:${var.image_tag}"
        ports = ["http"]
      }

      env {
        NODE_ENV = "production"
        PORT     = "${NOMAD_PORT_http}"
      }

      resources {
        cpu        = 300
        memory     = 256
        memory_max = 512
      }
    }
  }
}
