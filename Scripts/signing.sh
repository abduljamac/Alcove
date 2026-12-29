#!/bin/bash
# Run once. Makes the certificate that signs every release, so that alcove can update itself and keep the
# permissions macOS gave it. It is not an Apple certificate, so the first download is still not notarised.
#
# The key is only ever in the "release" environment of this repository on GitHub, where nothing but a
# version tag can use it. Nobody can read it back, not even you. If it is lost, run this again with
# --replace: everyone then installs the next version by hand and allows alcove once more.
set -euo pipefail
cd "$(dirname "$0")/.."

command -v gh >/dev/null || { echo "Install the GitHub CLI first: https://cli.github.com" >&2; exit 1; }
repo="$(gh repo view --json nameWithOwner -q .nameWithOwner)"

# The environment comes first, so that the key is never anywhere with weaker rules.
gh api --silent -X PUT "repos/$repo/environments/release" --input - <<< \
  '{"deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}'
rules="repos/$repo/environments/release/deployment-branch-policies"
allowed="$(gh api "$rules" -q '.branch_policies[] | .type + " " + .name')"
if [ -z "$allowed" ]; then gh api --silent -X POST "$rules" -f name='v*' -f type=tag; allowed="tag v*"; fi
[ "$allowed" = "tag v*" ] || { echo "The release environment also allows: $allowed" >&2; exit 1; }

# On its own line, so that a failure stops here instead of looking like an empty list.
secrets="$(gh secret list --env release)"
if grep -q '^SIGNING_CERTIFICATE' <<< "$secrets" && [ "${1:-}" != --replace ]; then
  echo "This repository already has one. A new one would make macOS ask everyone for permission again." >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cat > "$work/request.cnf" <<'END'
[req]
distinguished_name = name
x509_extensions = use
prompt = no
[name]
CN = alcove
[use]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
END
password="$(/usr/bin/openssl rand -hex 24)"
export password
/usr/bin/openssl req -x509 -newkey rsa:3072 -sha256 -nodes -days 7300 -config "$work/request.cnf" \
  -keyout "$work/key.pem" -out "$work/certificate.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/certificate.pem" \
  -out "$work/alcove.p12" -passout env:password
printf %s "$password" | gh secret set SIGNING_PASSWORD --env release
base64 -i "$work/alcove.p12" | gh secret set SIGNING_CERTIFICATE --env release

print="$(/usr/bin/openssl x509 -in "$work/certificate.pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g' | tr A-F a-f)"
sed -i '' "s/certificate leaf = H\"[0-9a-f]*\"/certificate leaf = H\"$print\"/" install.sh
echo "Done. Commit install.sh, which now accepts only releases signed with this certificate."
