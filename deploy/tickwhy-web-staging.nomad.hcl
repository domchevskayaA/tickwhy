# Tickwhy frontend (Next.js) — staging, internal only (Tailscale + auth-gateway).
# https://tickwhy-staging.0xhub.sh
#
#   nomad job run -var image_tag=<git-sha> deploy/tickwhy-web-staging.nomad.hcl

variable "image_tag" {
  type        = string
  description = "Git SHA tag of docker.0xhub.sh/tickwhy-web"
}

job "tickwhy-web-staging" {
  region      = "houston"
  namespace   = "tickwhy"
  datacenters = ["hostinger", "office"]
  type        = "service"
  node_pool   = "all"

  group "web" {
    count = 1

    network {
      port "http" {
        to = 3000
      }
    }

    service {
      name     = "tickwhy-web-staging"
      port     = "http"
      provider = "consul"

      tags = [
        "traefik-internal.enable=true",
        # Everything except /api/* (the API router's rule is longer, so it wins for /api).
        "traefik-internal.http.routers.tickwhy-web-staging.rule=Host(`tickwhy-staging.0xhub.sh`)",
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
