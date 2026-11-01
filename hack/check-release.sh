#!/usr/bin/env bash
# A release's files, checked the way the documentation tells users to check
# them: by release.yml's smoke job before the release is published, and by
# rehearse.yml for one already out.
#
#   GH_TOKEN=... bash hack/check-release.sh DIR VERSION [DOCS]
#
# DIR holds the release's files. DOCS is a directory of the documentation's
# Markdown: every verification command it shows must name the identity this
# script checks. Needs cosign 3, gh, jq and sudo (for a namespace with no
# network).
set -euo pipefail
dir=$(cd "${1:?usage: check-release.sh DIR VERSION [DOCS]}" && pwd)
version=${2:?usage: check-release.sh DIR VERSION [DOCS]}
docs=${3:-}
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { echo "::error::$*"; exit 1; }
ok() { echo "ok: $*"; }
# A command in a network namespace of its own, which has only a loopback
# interface, as the calling user: what it writes stays theirs.
offline() { sudo unshare --net --setuid "$(id -u)" --setgid "$(id -g)" -- "$@"; }

repo=Vishisht16/Syg
workflow=build.yml
signer="$repo/.github/workflows/$workflow"
identity="(?i)^https://github\\.com/vishisht16/syg/\\.github/workflows/build\\.yml@refs/(heads/main|tags/v.+)\$"
issuer=https://token.actions.githubusercontent.com
archive="syg_${version}_linux_amd64.tar.gz"

# Every file the checksums name is here, and is what they say.
(cd "$dir" && sha256sum --check --quiet --strict SHA256SUMS) || fail "SHA256SUMS does not check"
ok "SHA256SUMS: $(wc -l < "$dir/SHA256SUMS") files"

# What every archive holds.
want="README.md EULA.md PRIVACY.md THIRD_PARTY_NOTICES.txt completions/syg.bash completions/_syg completions/syg.fish completions/syg.ps1 man/syg.1"
for a in "$dir"/syg_"$version"_*.tar.gz "$dir"/syg_"$version"_*.zip; do
  case "$a" in *.zip) list=$(unzip -Z1 "$a") ;; *) list=$(tar tzf "$a") ;; esac
  for f in $want; do
    grep -qx "$f" <<<"$list" || fail "$f is not in $(basename "$a")"
  done
done
ok "each archive holds $want"

# install.sh, as a user runs it, with cosign 3 on the PATH: the checksum and
# the signature, from a mirror of the release.
mkdir -p "$work/mirror" "$work/bin"
ln -s "$dir" "$work/mirror/v$version"
SYG_DOWNLOAD_BASE="file://$work/mirror" SYG_VERSION="$version" SYG_INSTALL_DIR="$work/bin" \
  sh "$here/install.sh" 2> "$work/install.log" || { cat "$work/install.log"; fail "install.sh failed"; }
grep -q "checksum verified" "$work/install.log" || fail "install.sh did not check the checksum"
grep -q "signature verified" "$work/install.log" || { cat "$work/install.log"; fail "install.sh did not check the signature"; }
grep -qF "$identity" "$here/install.sh" || fail "install.sh does not name $identity"
ok "install.sh: checksum and signature verified"
syg=$work/bin/syg

# The signature of SHA256SUMS, and the provenance of an archive and a package.
cosign verify-blob "$dir/SHA256SUMS" --bundle "$dir/SHA256SUMS.sigstore.json" \
  --certificate-identity-regexp "$identity" --certificate-oidc-issuer "$issuer" > /dev/null 2>&1 \
  || fail "the signature of SHA256SUMS does not verify against $identity"
ok "SHA256SUMS signed by $workflow"
deb=$(find "$dir" -maxdepth 1 -name 'syg_*_amd64.deb' -printf '%f\n' | head -n 1)
[ -n "$deb" ] || fail "no amd64 .deb in $dir"
for f in "$archive" "$deb"; do
  gh attestation verify "$dir/$f" --repo "$repo" --signer-workflow "$signer" > /dev/null \
    || fail "the provenance of $f does not verify against $signer"
done
ok "provenance of $archive and $deb, signed by $workflow"

# Offline, from the release's .intoto.jsonl and a trusted root fetched here:
# in a namespace with no network at all.
gh attestation trusted-root > "$work/trusted_root.jsonl"
offline env -u GH_TOKEN HOME="$work" PATH="$PATH" \
  gh attestation verify "$dir/$archive" --repo "$repo" --signer-workflow "$signer" \
  --bundle "$dir/syg_$version.intoto.jsonl" --custom-trusted-root "$work/trusted_root.jsonl" > /dev/null \
  || fail "$archive does not verify offline from syg_$version.intoto.jsonl"
ok "provenance verified offline, from syg_$version.intoto.jsonl"

# The source statement: which tag and commit the archive was built from.
gh attestation verify "$dir/$archive" --repo "$repo" --signer-workflow "$signer" \
  --predicate-type https://syg.vishisht.tech/attestations/source/v1 --format json > "$work/source.json" \
  || fail "$archive has no source statement signed by $workflow"
jq -e --arg tag "v$version" '.[0].verificationResult.statement.predicate | .tag == $tag and (.commit | test("^[0-9a-f]{40}$"))' \
  "$work/source.json" > /dev/null || fail "the source statement does not name v$version and a commit"
ok "source statement: $(jq -r '.[0].verificationResult.statement.predicate | .tag + " at " + .commit' "$work/source.json")"

# Two SBOMs per archive, each naming Syg itself at the release's version, as
# the binary records it (go version -m): scanners match the OpenVEX
# statements to the binary by that version. A build from a checkout without
# the tag records a pseudo-version instead (1.0.0-rc.4's did).
purl="pkg:golang/github.com/vishisht16/syg@v$version"
for a in "$dir"/syg_"$version"_*.tar.gz "$dir"/syg_"$version"_*.zip; do
  b=$(basename "$a")
  jq -e '.spdxVersion' "$a.spdx.json" > /dev/null || fail "$b.spdx.json is not SPDX"
  jq -e '.bomFormat == "CycloneDX"' "$a.cdx.json" > /dev/null || fail "$b.cdx.json is not CycloneDX"
  got=$(jq -r '[.packages[] | select(.name == "github.com/vishisht16/syg") | .versionInfo] | unique | join(" ")' "$a.spdx.json")
  [ "$got" = "v$version" ] || fail "$b.spdx.json names github.com/vishisht16/syg at ${got:-no version}, not v$version"
  got=$(jq -r '[.. | objects | select(.purl? and (.purl | tostring | startswith("pkg:golang/github.com/vishisht16/syg@"))) | .purl] | unique | join(" ")' "$a.cdx.json")
  [ "$got" = "$purl" ] || fail "$b.cdx.json names ${got:-no Syg}, not $purl"
done
ok "SPDX and CycloneDX SBOMs for each archive, naming $purl"

# The OpenVEX document, if the release has one (it has none when no advisory
# needs a statement): signed and attested by the build workflow, OpenVEX
# v0.2.0, and about this release's binaries.
vex=syg_$version.openvex.json
if [ -f "$dir/$vex" ]; then
  cosign verify-blob "$dir/$vex" --bundle "$dir/$vex.sigstore.json" \
    --certificate-identity-regexp "$identity" --certificate-oidc-issuer "$issuer" > /dev/null 2>&1 \
    || fail "the signature of $vex does not verify against $identity"
  jq -e --arg id "https://github.com/$repo/releases/download/v$version/$vex" --arg purl "$purl" '
    .["@context"] == "https://openvex.dev/ns/v0.2.0" and .["@id"] == $id and .version >= 1
    and (.author | length > 0) and (.timestamp | test("^\\d{4}-\\d\\d-\\d\\dT\\d\\d:\\d\\d:\\d\\dZ$"))
    and (.statements | length > 0)
    and all(.statements[];
      (.vulnerability.name | length > 0)
      and (.products | length == 1 and .[0]["@id"] == $purl and .[0].identifiers.purl == $purl)
      and (.status | IN("not_affected", "affected", "fixed", "under_investigation"))
      and (.status != "not_affected" or ((.justification // "") != "" or (.impact_statement // "") != ""))
      and (.status != "affected" or (.action_statement // "") != ""))' "$dir/$vex" > /dev/null \
    || fail "$vex is not an OpenVEX v0.2.0 document whose statements are about $purl"
  gh attestation verify "$dir/$archive" --repo "$repo" --signer-workflow "$signer" \
    --predicate-type https://openvex.dev/ns/v0.2.0 --format json > "$work/vex.json" \
    || fail "$archive has no OpenVEX attestation signed by $workflow"
  jq -e --slurpfile doc "$dir/$vex" '.[0].verificationResult.statement.predicate == $doc[0]' "$work/vex.json" > /dev/null \
    || fail "the OpenVEX attestation of $archive is not $vex"
  ok "$vex: signed and attested by $workflow, $(jq '.statements | length' "$dir/$vex") statements about $purl"
else
  ok "no OpenVEX document: no advisory needs a statement"
fi

# The JSON output names its schema; the bash completion loads.
"$syg" init "$work/m" --service api > /dev/null 2>&1
"$syg" check --format json "$work/m" | jq -e '."$schema" == "https://syg.vishisht.tech/schemas/diagnostics-v1.json"' > /dev/null \
  || fail "--format json does not name its schema"
bash -c 'source <("$1" completion bash) && complete -p syg' _ "$syg" > /dev/null || fail "the bash completion does not load"
ok "--format json names its schema; the bash completion loads"

# With no network at all, and statistics on, as in CI and on a laptop:
# check, build and version exit as they would, and soon.
for ci in true ""; do
  for args in "check $work/m" "build $work/m -o $work/out" "version"; do
    start=$(date +%s%N)
    # shellcheck disable=SC2086 # the arguments are words
    offline env -i PATH=/usr/bin:/bin HOME="$work/home" GITHUB_ACTIONS="$ci" \
      SYG_CONFIG_DIR="$work/config" "$syg" $args > /dev/null 2>&1 || fail "syg $args failed with no network (CI: ${ci:-no})"
    ms=$(( ($(date +%s%N) - start) / 1000000 ))
    [ "$ms" -lt 3000 ] || fail "syg $args took ${ms} ms with no network (CI: ${ci:-no})"
  done
done
code=0
offline env -i PATH=/usr/bin:/bin HOME="$work/home" "$syg" schema vendor --from https://example.com/crds.yaml "$work/m" > /dev/null 2>&1 || code=$?
[ "$code" = 2 ] || fail "schema vendor with no network exited $code, not 2"
ok "with no network: check, build and version as usual, schema vendor exits 2"

# Every verification command the documentation shows names this identity.
if [ -n "$docs" ]; then
  n=0
  while IFS= read -r line; do
    n=$((n + 1))
    case "$line" in
      *--certificate-identity-regexp*) got=$(sed -n "s/.*--certificate-identity-regexp '\\([^']*\\)'.*/\\1/p" <<<"$line") ; [ "$got" = "$identity" ] || fail "the documentation names the identity $got: $line" ;;
      *--signer-workflow*) got=$(sed -n 's/.*--signer-workflow \([^ ]*\).*/\1/p' <<<"$line") ; [ "$got" = "$signer" ] || fail "the documentation names the signer $got: $line" ;;
    esac
  done < <(cat "$docs"/*.md "$here/SECURITY.md" | grep -E -e "--certificate-identity-regexp '|--signer-workflow ")
  [ "$n" -ge 6 ] || fail "only $n verification commands found in the documentation"
  ok "the documentation's $n verification commands name $workflow"
fi
echo "release $version: every check passed"
