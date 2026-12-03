# Deploying to Houston

Tickwhy runs on the Houston Nomad cluster in the `tickwhy` namespace, as two jobs per environment:

| Job | Image | Route |
|---|---|---|
| `tickwhy-web` | `docker.0xhub.sh/tickwhy-web:<sha>` | `https://tickwhy.app/*` |
| `tickwhy-api` | `docker.0xhub.sh/tickwhy-api:<sha>` | `https://tickwhy.app/api/*` |
| `tickwhy-web-staging` / `tickwhy-api-staging` | same images | `https://tickwhy-staging.0xhub.sh` (tailnet only) |

The frontend and the API share one hostname: Traefik sends `/api/*` to the API (its rule is longer, so it wins) and everything else to the frontend. The frontend image is built with `NEXT_PUBLIC_API_URL=/`, so the browser calls the API on the same origin, with no CORS involved.

Images are multi-arch (`linux/amd64` + `linux/arm64`) because Houston mixes x86 VPS nodes and ARM Raspberry Pis. Tags are git SHAs; never `latest`.

## One-time setup

1. Finish the Houston bootstrap packet (Tailscale, Vault login with TOTP, Nomad token, `docker login docker.0xhub.sh`).
2. Store the API's secrets in Vault. Every key under `kv/apps/tickwhy/backend` becomes an environment variable of the API job:
   ```bash
   set -a; source backend/.env; set +a
   vault kv put kv/apps/tickwhy/backend \
     FINNHUB_API_KEY="$FINNHUB_API_KEY" \
     TWELVEDATA_API_KEY="$TWELVEDATA_API_KEY" \
     ANTHROPIC_API_KEY="$ANTHROPIC_API_KEY" \
     LANGSMITH_API_KEY="$LANGSMITH_API_KEY"
   ```
   Non-secret settings (`CORS_ORIGINS`, LangSmith project/endpoint) live in the job files' `env` blocks. The Postgres connection string (`kv/apps/tickwhy/prod/postgres/dsn`) is provisioned by the Houston operator.
3. Public domain: the Houston operator must add `tickwhy.app` to the public-domain list and the Cloudflare Tunnel. Until then, the production jobs run but `https://tickwhy.app` isn't routed.

## Deploy

```bash
# Build + push the current commit (both architectures), deploy to staging
deploy/houston.sh staging

# Check https://tickwhy-staging.0xhub.sh in a browser (on the tailnet), then promote that tag:
deploy/houston.sh prod <tag>
```

The script refuses to build with uncommitted changes (the tag must match the code), skips images that already exist, checks both architectures are in the registry, and asks for confirmation before touching production.

## Operate

```bash
export NOMAD_NAMESPACE=tickwhy
nomad job status tickwhy-api                       # versions, allocations
nomad alloc logs -f -stderr <alloc-id>             # uvicorn logs go to stderr
nomad job revert tickwhy-api <version>             # roll back
nomad job run -var image_tag=<old-sha> deploy/tickwhy-api.nomad.hcl   # or re-deploy an older tag
```

## Notes

- Production runs two copies of each job. `tickwhy-web` is stateless. The `tickwhy-api` copies share their cache, data-provider rate limiters and AI usage limits through Postgres (`kv/apps/tickwhy/prod/postgres/dsn` → `DATABASE_URL`), so the limits apply to the whole site and `count` can change freely. Staging uses the same database but its own schema (`DATABASE_SCHEMA=staging`), so it never shares cache entries or usage counts with production.
- `tickwhy-api` rolls out one copy at a time and reverts automatically if the new version doesn't pass its health check.
- The production API also accepts cross-origin calls from `https://tickwhy.vercel.app` (the Vercel copy of the frontend, built with `NEXT_PUBLIC_API_URL=https://tickwhy.app`).
- The frontend Docker build runs once natively (`--platform=$BUILDPLATFORM`) and only the small runtime stage is per-arch, so Next's native compiler never runs under QEMU. `sharp` is stripped from the image (it's only for `next/image`, which is disabled in this build).
- The Vercel deployment keeps working unchanged: `NEXT_OUTPUT=standalone` is only set in the Docker build.
