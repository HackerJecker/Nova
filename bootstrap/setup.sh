#!/usr/bin/env bash
#
# Nova bootstrap — one command to go from clone to deployed Worker with
# click-auth working.
#
#   bash bootstrap/setup.sh
#
# What it does:
#   1. installs dependencies
#   2. wrangler login          (browser OAuth — Cloudflare login is handled
#                               for you; no API tokens to manage)
#   3. creates the D1 database + R2 bucket and applies the schema
#   4. generates the internal secrets (JWT / stream / internal HMAC)
#   5. prompts for the Google + GitHub OAuth app credentials
#   6. deploys, detects your workers.dev URL, prints the exact OAuth
#      redirect URIs to register, and verifies /healthz
#
# Skippable in CI: set NOVA_SKIP_LOGIN=1 (uses CLOUDFLARE_API_TOKEN instead).
set -euo pipefail

cd "$(dirname "$0")/.."

BOLD='\033[1m'; DIM='\033[2m'; CYAN='\033[36m'; YELLOW='\033[33m'; GREEN='\033[32m'; RED='\033[31m'; OFF='\033[0m'
say()  { printf "${CYAN}${BOLD}> %s${OFF}\n" "$1"; }
ok()   { printf "${GREEN}  ok:${OFF} %s\n" "$1"; }
warn() { printf "${YELLOW}  !:${OFF} %s\n" "$1"; }
die()  { printf "${RED}  error:${OFF} %s\n" "$1" >&2; exit 1; }

command -v node >/dev/null || die "Node.js 20+ is required (https://nodejs.org)"
NODE_MAJOR=$(node -e 'process.stdout.write(String(process.versions.node.split(".")[0]))')
[ "$NODE_MAJOR" -ge 20 ] || die "Node.js 20+ required, found $(node -v)"
command -v openssl >/dev/null || die "openssl is required for secret generation"
command -v jq >/dev/null || warn "jq not found — used by the Actions runners; install it later if needed"

# ---------------------------------------------------------------- 1. deps
say "Installing dependencies"
npm install --no-audit --no-fund > /dev/null 2>&1 || npm install --no-audit --no-fund
ok "dependencies installed"

W() { npx --yes wrangler "$@"; }

# ---------------------------------------------------------------- 2. login
if [ "${NOVA_SKIP_LOGIN:-0}" = "1" ]; then
  warn "NOVA_SKIP_LOGIN=1 — skipping wrangler login (assuming CLOUDFLARE_API_TOKEN is set)"
else
  say "Cloudflare login — a browser window will open and Wrangler handles everything"
  if W whoami 2>/dev/null | grep -q "You are logged in"; then
    ok "already logged in"
  else
    W login
    ok "logged in"
  fi
fi

# ---------------------------------------------------------------- 3. resources
say "Creating D1 database (nova-db)"
D1_ID=""
if CREATE_OUT=$(W d1 create nova-db 2>&1); then
  D1_ID=$(printf '%s' "$CREATE_OUT" | grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' | head -1 || true)
  ok "created nova-db"
else
  warn "create failed (probably exists) — looking it up"
  D1_ID=$(W d1 list 2>/dev/null | grep -B1 -A6 "nova-db" | grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' | head -1 || true)
fi
[ -n "$D1_ID" ] || die "could not determine the D1 database id"

if grep -q "REPLACE_WITH_D1_ID" backend/wrangler.jsonc; then
  node -e "const fs=require('fs');const id=process.argv[1];const p='backend/wrangler.jsonc';fs.writeFileSync(p,fs.readFileSync(p,'utf8').replace('REPLACE_WITH_D1_ID',id))" "$D1_ID"
  ok "wrangler.jsonc updated with database id $D1_ID"
else
  ok "wrangler.jsonc already has a database id"
fi

say "Creating R2 bucket (nova-media)"
W r2 bucket create nova-media 2>/dev/null && ok "created nova-media" || ok "nova-media already exists"

say "Applying D1 schema"
(cd backend && W d1 execute nova-db --remote --file migrations/0001_init.sql -y) && ok "remote schema applied"
(cd backend && W d1 execute nova-db --local --file migrations/0001_init.sql -y) > /dev/null 2>&1 && ok "local dev schema applied"

# ---------------------------------------------------------------- 4. internal secrets
say "Generating internal secrets"
gen() { openssl rand -hex 32; }
JWT_SECRET_VAL="$(gen)"
STREAM_SECRET_VAL="$(gen)"
INTERNAL_SECRET_VAL="$(gen)"

put_secret() { # name value
  printf '%s' "$2" | (cd backend && W secret put "$1") > /dev/null 2>&1 && ok "secret $1 set" || die "failed to set secret $1"
}

put_secret JWT_SECRET "$JWT_SECRET_VAL"
put_secret STREAM_HMAC_SECRET "$STREAM_SECRET_VAL"
put_secret INTERNAL_HMAC_SECRET "$INTERNAL_SECRET_VAL"

# ---------------------------------------------------------------- 5. OAuth apps
printf '\n'
say "OAuth app credentials (click-auth for the website)"
printf "${DIM}   Google:  https://console.cloud.google.com/apis/credentials  ->  Create OAuth client ID (Web application)\n"
printf "   GitHub:  https://github.com/settings/developers             ->  New OAuth App\n"
printf "   Your redirect URIs (fill them in on both dashboards after step 6 prints your URL):${OFF}\n"
printf "${DIM}     https://<your-worker>.workers.dev/auth/google/callback\n"
printf "     https://<your-worker>.workers.dev/auth/github/callback${OFF}\n\n"

ask() { # prompt var
  printf "${CYAN}  %s${OFF}" "$1"
  read -r "$2"
}

ask "Google Client ID        (enter to skip): " GOOGLE_ID
ask "Google Client Secret    (enter to skip): " GOOGLE_SECRET
ask "GitHub Client ID        (enter to skip): " GITHUB_ID
ask "GitHub Client Secret    (enter to skip): " GITHUB_SECRET
ask "GitHub repo for runners (owner/name, enter to skip): " GITHUB_REPO

if [ -n "${GOOGLE_ID:-}" ]; then
  put_secret GOOGLE_CLIENT_ID "$GOOGLE_ID"
  put_secret GOOGLE_CLIENT_SECRET "$GOOGLE_SECRET"
else
  warn "skipped Google — the Google button will not work until its secrets are set"
fi
if [ -n "${GITHUB_ID:-}" ]; then
  put_secret GITHUB_CLIENT_ID "$GITHUB_ID"
  put_secret GITHUB_CLIENT_SECRET "$GITHUB_SECRET"
else
  warn "skipped GitHub — the GitHub button will not work until its secrets are set"
fi
if [ -n "${GITHUB_REPO:-}" ]; then
  node -e "const fs=require('fs');const p='backend/wrangler.jsonc';fs.writeFileSync(p,fs.readFileSync(p,'utf8').replace('your-org/nova', process.argv[1]))" "$GITHUB_REPO"
  ok "github_repo var set to $GITHUB_REPO (also set the GHA_TOKEN secret to dispatch jobs)"
fi

# ---------------------------------------------------------------- 6. deploy
say "Deploying the Worker (website + API in one deploy)"
(cd backend && node scripts/sync-ui.mjs && W deploy > /tmp/nova_deploy.log) || die "deploy failed — see /tmp/nova_deploy.log"
URL=$(grep -oE 'https://[a-zA-Z0-9.-]+\.workers\.dev' /tmp/nova_deploy.log | head -1 || true)
[ -n "$URL" ] || die "deployed but could not detect the workers.dev URL"
ok "deployed at $URL"

# ---------------------------------------------------------------- 7. verify
say "Health check"
if curl -fsS "$URL/healthz" | grep -q '"ok"'; then
  ok "$URL/healthz responds"
else
  warn "health check did not respond yet — propagation can take a few seconds"
fi

# ---------------------------------------------------------------- summary
printf '\n'
printf "${GREEN}${BOLD}Nova is live: %s${OFF}\n" "$URL"
printf '\n'
printf "  Next steps:\n"
printf "   1. Register the OAuth redirect URIs in both provider dashboards:\n"
printf "        ${BOLD}$URL/auth/google/callback${OFF}\n"
printf "        ${BOLD}$URL/auth/github/callback${OFF}\n"
printf "   2. If you skipped a provider above, set it later:\n"
printf "        (cd backend && npx wrangler secret put GOOGLE_CLIENT_ID)   # etc.\n"
printf "   3. Open ${BOLD}$URL${OFF}  ->  click 'Continue with Google/GitHub'  ->  you are in.\n"
printf "   4. Job runners: add the repository secrets from .github/workflows/acquire.yml\n"
printf "      (NOVA_WORKER_URL=$URL, INTERNAL_HMAC_SECRET=<copy from: cd backend && npx wrangler secret list>)\n"
printf '\n'
printf "  Local development:  (cd backend && cp .dev.vars.example .dev.vars && npm run dev)\n"
printf '\n'
