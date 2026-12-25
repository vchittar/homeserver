#!/usr/bin/env bash
# Scans the repo for anything that could identify you or your server before you commit.
#
#   ./scripts/check-leaks.sh            # scan everything tracked + staged
#
# 1. Generic patterns (below): real-looking IPs, tailnet names, tokens, keys, emails.
# 2. Your personal deny-list: scripts/denylist.local (git-ignored), one literal
#    string per line — your LAN IP, Tailscale IP, tailnet name, hostname, city,
#    usernames, email... Anything that must never appear in this repo.
#
# Exits 1 if anything is found. Wire it into a pre-commit hook:
#   ln -s ../../scripts/check-leaks.sh .git/hooks/pre-commit
set -uo pipefail
cd "$(git rev-parse --show-toplevel)"

files=$(git ls-files -co --exclude-standard | grep -v -E '^scripts/check-leaks\.sh$')
found=0

# Placeholders used in the docs are fine.
ALLOW='your-tailnet|<[a-z-]+>|100\.64\.0\.0/10|100\.x\.y\.z|[=:] *0\.00\b|example\.(com|org)'

check() { # $1 = label, $2 = extended regex
  local hits
  hits=$(echo "$files" | xargs grep -nIE "$2" 2>/dev/null | grep -vE "$ALLOW" || true)
  if [ -n "$hits" ]; then echo "✗ $1"; echo "$hits" | sed 's/^/    /'; found=1; fi
}

# Private LAN ranges with a real host part (docs use 192.168.1.x / 100.x.y.z placeholders)
check "LAN IP address"        '\b(10\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}|192\.168\.([02-9]|[1-9][0-9]+)\.[0-9]{1,3}|172\.(1[6-9]|2[0-9]|3[0-1])\.[0-9]+\.[0-9]+)\b'
check "Tailscale IP"          '\b100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.[0-9]{1,3}\.[0-9]{1,3}\b'
check "Real tailnet name"     '[a-z]+-[a-z]+\.ts\.net'
check "Email address"         '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.(com|net|org|io|me)\b'
check "Plex claim token"      'claim-[A-Za-z0-9_-]{10,}'
check "Tailscale auth key"    'tskey-[a-z]+-[A-Za-z0-9]{8,}'
check "Private key block"     'BEGIN [A-Z ]*PRIVATE KEY'
check "GitHub token"          'gh[pousr]_[A-Za-z0-9]{20,}'
check "Generic secret value"  '(API_KEY|_TOKEN|_PASS(WORD)?|SECRET[A-Z_]*)=[A-Za-z0-9+/_$-]{16,}'
check "bcrypt / API hash"     '\$2[aby]\$[0-9]{2}\$'
check "Lat/long coordinates"  '(LAT|LON|latitude|longitude)[=:] *-?[0-9]{1,3}\.[0-9]{2,}'

if [ -f scripts/denylist.local ]; then
  while IFS= read -r term; do
    [ -z "$term" ] && continue; case "$term" in \#*) continue;; esac
    hits=$(echo "$files" | xargs grep -nIiF -- "$term" 2>/dev/null || true)
    if [ -n "$hits" ]; then echo "✗ deny-list term (hidden)"; echo "$hits" | sed -E 's/:.*$/: <match>/' | sed 's/^/    /'; found=1; fi
  done < scripts/denylist.local
else
  echo "! No scripts/denylist.local — only generic patterns were checked."
fi

if [ $found -eq 0 ]; then echo "✓ No leaks found."; fi
exit $found
