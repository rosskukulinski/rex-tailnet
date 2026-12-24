#!/bin/sh
# Downloads a Rex release into a directory and checks its sha256.
#
#   tests/ci/install-rex.sh VERSION DIR
#
# VERSION is a pinned release below, or "preview" / "snapshot" for the newest
# build on that channel, checked against the sha256 that the channel's release
# list publishes. Prints the path of the rex binary.
set -eu

version=$1
dir=$2

case "$(uname -s)-$(uname -m)" in
Linux-x86_64) artifact=rex-linux-amd64.tar.gz ;;
Linux-aarch64 | Linux-arm64) artifact=rex-linux-arm64.tar.gz ;;
Darwin-arm64) artifact=rex-darwin-arm64.zip ;;
Darwin-x86_64) artifact=rex-darwin-amd64.zip ;;
*) echo "install-rex: unsupported platform $(uname -s)-$(uname -m)" >&2; exit 1 ;;
esac

# Pinned releases: commit, then the sha256 of each artifact. The preview.3
# hashes are the ones its release list published. preview.2 is no longer in a
# release list, so its hashes were recorded when it was current; the macOS
# binary is signed by Superlogical (team AG92C3PT77).
pin() {
	case "$1/$2" in
	1.1.0-preview.2/*) commit=be7e4dfeaaa349aba882553a7f6ea50d7ee983e2 ;;
	1.1.0-preview.3/*) commit=1e625b63678f34ed0d18abe8de2cce6bd3308c30 ;;
	*) return 1 ;;
	esac
	case "$1/$2" in
	1.1.0-preview.2/rex-linux-amd64.tar.gz) sha=593912fe913b7d4739c0da351e7c34982691e8c82cbad4deccf527438cd04521 ;;
	1.1.0-preview.2/rex-darwin-arm64.zip) sha=92aae922748305d0f42193598871949cc9e3de2823114236bfddd8c7d9a74bce ;;
	1.1.0-preview.3/rex-linux-amd64.tar.gz) sha=7d550c4a61b7c1ab010a5c560fe495afd0b42bb130e402467c04fdb0ebf8ebf3 ;;
	1.1.0-preview.3/rex-darwin-arm64.zip) sha=149b2b4f37c56a1014baf03cc84868d7195dca4849f5a1d4a4d4a60f7c346575 ;;
	*) echo "install-rex: no pinned $2 for $1" >&2; exit 1 ;;
	esac
	url="https://blob.superlogical.com/download/rex/preview/$commit/$2"
}

if ! pin "$version" "$artifact"; then
	case "$version" in
	preview | snapshot | stable) ;;
	*) echo "install-rex: unknown version $version" >&2; exit 1 ;;
	esac
	list=$(curl -fsSL "https://blob.superlogical.com/api/releases/rex/$version")
	eval "$(printf '%s' "$list" | python3 -I -c '
import json, sys
d = json.load(sys.stdin)
a = [x for x in d["artifacts"] if x["filename"] == sys.argv[1]]
if not a:
    sys.exit("install-rex: channel has no " + sys.argv[1])
print("url=%s sha=%s" % (a[0]["downloadUrl"], a[0]["sha256"]))
print("echo \"install-rex: %s is %s\" >&2" % (d["channel"], d["version"]))
' "$artifact")"
fi

mkdir -p "$dir"
curl -fsSL -o "$dir/$artifact" "$url"
if command -v sha256sum >/dev/null 2>&1; then
	echo "$sha  $dir/$artifact" | sha256sum -c - >&2
else
	echo "$sha  $dir/$artifact" | shasum -a 256 -c - >&2
fi
case "$artifact" in
*.zip) (cd "$dir" && unzip -o -q "$artifact") ;;
*) tar xzf "$dir/$artifact" -C "$dir" ;;
esac
rm "$dir/$artifact"
"$dir/rex" version >&2
echo "$dir/rex"
