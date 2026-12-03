# Multi-arch (linux/amd64 + linux/arm64) image for Houston.
#
# The build stages run once on the *build* machine's native platform: Next's
# compiled output (.next/standalone) is plain JavaScript, so only the small
# runtime stage is per-architecture. This avoids running Next's native SWC
# compiler under QEMU emulation, which is slow and can crash.

FROM --platform=$BUILDPLATFORM node:22-alpine AS deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci

FROM --platform=$BUILDPLATFORM node:22-alpine AS build
WORKDIR /app
COPY --from=deps /app/node_modules ./node_modules
COPY . .
# Baked into the browser bundle. "/" = the API is on the same origin under /api
# (Traefik routes tickwhy.app/api/* to the backend).
ARG NEXT_PUBLIC_API_URL=/
ENV NEXT_PUBLIC_API_URL=$NEXT_PUBLIC_API_URL \
    NEXT_OUTPUT=standalone \
    NEXT_TELEMETRY_DISABLED=1
RUN npm run build \
    # sharp's native binary matches the build machine, not the target arch; it's
    # only used by next/image optimization, which is disabled for this build.
    && rm -rf .next/standalone/node_modules/@img .next/standalone/node_modules/sharp

FROM node:22-alpine AS run
WORKDIR /app
ENV NODE_ENV=production \
    NEXT_TELEMETRY_DISABLED=1 \
    HOSTNAME=0.0.0.0 \
    PORT=3000
RUN addgroup -S app && adduser -S app -G app
COPY --from=build --chown=app:app /app/.next/standalone ./
COPY --from=build --chown=app:app /app/.next/static ./.next/static
COPY --from=build --chown=app:app /app/public ./public
USER app
EXPOSE 3000
CMD ["node", "server.js"]
