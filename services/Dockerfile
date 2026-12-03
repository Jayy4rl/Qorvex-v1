# Qorvex services (indexer + API, relay, keeper, filler, price pusher, faucet, Brevis bridge).
# Build from the repository root: docker build -f services/Dockerfile .

# ---- Brevis bridge (Go), used by the demo track-record import and private backtests ----
FROM golang:1.24 AS bridge
WORKDIR /src/circuits
COPY circuits/go.mod circuits/go.sum ./
RUN go mod download
COPY circuits/ ./
RUN CGO_ENABLED=0 go build -o /out/bridge ./cmd/bridge

# ---- Node services ----
FROM node:24-slim
WORKDIR /repo
ENV NODE_ENV=production \
    npm_config_update_notifier=false

COPY package.json package-lock.json ./
COPY services/package.json services/
COPY app/package.json app/
# The SDK builds itself on install (prepare), so its sources go in first.
COPY packages/sdk packages/sdk
RUN npm ci -w packages/sdk -w services --include=dev --no-audit --no-fund \
 && test -f packages/sdk/dist/index.js || npm run build -w @qorvex/sdk

COPY services services
COPY contracts/deployments/base-sepolia.json contracts/deployments/base-sepolia.json
COPY --from=bridge /out/bridge circuits/bin/bridge

# Base Sepolia defaults; every value can be overridden in the host's variables.
# Secrets (KEEPER_PRIVATE_KEY, MARKET_SIM_KEY, CURATOR_BOT_KEY, BREVIS_BRIDGE_KEY, ORACLE_SIGNER_KEYS) are never baked in.
ENV DEPLOYMENT=/repo/contracts/deployments/base-sepolia.json \
    RPC_URL=https://sepolia.base.org \
    DB_PATH=/data/qorvex.db \
    DEMO=1 \
    POLL_MS=4000 \
    LOG_BATCH=200 \
    PORT=8787

RUN mkdir -p /data
WORKDIR /repo/services
EXPOSE 8787
CMD ["npx", "tsx", "src/index.ts"]
