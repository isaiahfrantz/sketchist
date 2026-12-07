# GutterPen build/test image — everything the web toolchain needs lives here,
# so the host OS gets no build libs or tools (podman/docker friendly).
#
#   podman build -t gutterpen-build .
#   podman run --rm gutterpen-build pnpm test                 # 150 unit tests
#   podman run --rm gutterpen-build pnpm --filter web build   # production build
#
# E2E specs need a browser inside the image (host runs them with the system
# browsers via GPEN_E2E_BROWSER); the Electron GUI needs a display — run that
# on a real desktop, not here.
FROM node:24-slim

# corepack (bundled with node) resolves pnpm@12.15.0 from packageManager pin;
# no global package installs, nothing touches the host.
ENV COREPACK_ENABLE_DOWNLOAD_PROMPT=0
# web/toolchain image: skip the ~100 MB Electron binary download (the desktop
# GUI runs on a real desktop; remove this line if you build the shell here too)
ENV ELECTRON_SKIP_BINARY_DOWNLOAD=1

WORKDIR /app

# manifests first (better layer cache), then sources
COPY package.json pnpm-lock.yaml pnpm-workspace.yaml vitest.config.ts tsconfig.base.json ./
COPY packages ./packages
COPY apps ./apps
COPY e2e ./e2e
COPY docs ./docs

RUN corepack enable && pnpm install --frozen-lockfile

CMD ["pnpm", "test"]
