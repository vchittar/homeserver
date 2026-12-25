#!/usr/bin/env bash
# Scans the repo for anything that could identify you or your server before you commit.
#
#   ./scripts/check-leaks.sh            # scan working tree AND what's staged for commit
#
# 1. Generic patterns (below): real-looking IPs, tailnet names, tokens, keys, emails.
# 2. Your personal deny-list: scripts/denylist.local (git-ignored), one literal
#    string per line — your LAN IP, Tailscale IP, tailnet name, hostname, city,
#    usernames, email... Anything that must never appear in this repo.
#
# Two copies are scanned, because they can differ: the files on disk, and the staged
# (index) version that `git commit` will actually record. A secret that is staged and
# then deleted from the working file is still caught.
#
# Placeholders are allowed per *match*, not per line, so a line holding a placeholder
# and a real value is still flagged.
#
# Exits 1 if anything is found. Wire it into a pre-commit hook:
#   ln -s ../../scripts/check-leaks.sh .git/hooks/pre-commit
# This is a safety net, not a guarantee. For a second opinion: `gitleaks git .`
set -uo pipefail
cd "$(git rev-parse --show-toplevel)"

SELF='scripts/check-leaks.sh'
snap=$(mktemp -d); trap 'rm -rf "$snap"' EXIT
git checkout-index -a --prefix="$snap/"            # the staged version of every tracked file
rm -f "$snap/$SELF"
work=$(git ls-files -co --exclude-standard | grep -vxF "$SELF")
found=0

# Exact placeholders used in the docs. Compared against the matched text only.
ALLOW='^(192\.168\.1\.(50|0|255)|git@github\.com|100\.64\.0\.0|100\.x\.y\.z|[a-z.-]*your-tailnet\.ts\.net|[^@]+@example\.(com|org)|(LAT|LON|latitude|longitude)[=:] *-?0\.0+)$'

# grep -o over both copies → "path:line:match", placeholders dropped, de-duplicated.
search() { # $1 = grep flags, $2 = pattern
  {
    printf '%s\n' "$work" | tr '\n' '\0' | xargs -0 grep -HnoI $1 -- "$2" 2>/dev/null
    (cd "$snap" && grep -rHnoI $1 -- "$2" . 2>/dev/null | sed 's#^\./##')
  } | sort -u
}

check() { # $1 = label, $2 = extended regex, $3 = extra grep flags (optional)
  local hits
  hits=$(search "-E ${3:-}" "$2" | awk -v allow="$ALLOW" '{ m=$0; sub(/^[^:]*:[0-9]+:/, "", m); if (m !~ allow) print }')
  if [ -n "$hits" ]; then echo "✗ $1"; echo "$hits" | sed 's/^/    /'; found=1; fi
}

check "LAN IP address"        '\b(10\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}|192\.168\.[0-9]{1,3}\.[0-9]{1,3}|172\.(1[6-9]|2[0-9]|3[0-1])\.[0-9]{1,3}\.[0-9]{1,3})\b'
check "Tailscale IP"          '\b100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.[0-9]{1,3}\.[0-9]{1,3}\b'
check "Real tailnet name"     '[a-z0-9.-]*[a-z0-9]+-[a-z0-9]+\.ts\.net'
check "Email address"         '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.(com|net|org|io|me|edu)\b'
check "Plex claim token"      'claim-[A-Za-z0-9_-]{10,}'
check "Tailscale auth key"    'tskey-[a-z]+-[A-Za-z0-9]{8,}'
check "Private key block"     'BEGIN [A-Z ]*PRIVATE KEY'
check "GitHub token"          'gh[pousr]_[A-Za-z0-9]{20,}'
# Any *KEY / *TOKEN / *PASS / *PASSWORD / *SECRET name (env or YAML) with a long literal value
check "Secret-looking value"  '[A-Za-z0-9_]*(KEY|TOKEN|PASS|PASSWORD|SECRET|PASSPHRASE)[A-Za-z0-9_]*["'"'"']? *[=:] *["'"'"']?[A-Za-z0-9+/_.-]{16,}' '-i'
check "bcrypt hash"           '\$2[aby]\$[0-9]{2}\$'
check "Lat/long coordinates"  '(LAT|LON|latitude|longitude)[=:] *-?[0-9]{1,3}\.[0-9]{2,}'

if [ -f scripts/denylist.local ]; then
  while IFS= read -r term; do
    [ -z "$term" ] && continue; case "$term" in \#*) continue;; esac
    hits=$(search "-iF" "$term" | cut -d: -f1-2)
    if [ -n "$hits" ]; then echo "✗ deny-list term (hidden)"; echo "$hits" | sed 's/$/: <match>/; s/^/    /'; found=1; fi
  done < scripts/denylist.local
else
  echo "! No scripts/denylist.local: only generic patterns were checked."
fi

if [ $found -eq 0 ]; then echo "✓ No leaks found."; fi
exit $found
