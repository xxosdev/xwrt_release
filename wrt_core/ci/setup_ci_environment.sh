#!/usr/bin/env bash
set -euo pipefail

source /etc/os-release
if [[ ${ID:-} != ubuntu || ${VERSION_CODENAME:-} != noble || $(dpkg --print-architecture) != amd64 ]]; then
    echo "CI build setup requires Ubuntu 24.04 (amd64)." >&2
    exit 1
fi

export DEBIAN_FRONTEND=noninteractive
printf 'APT::Install-Recommends "false";\n' > /etc/apt/apt.conf.d/99-wrt-ci

if ! command -v curl >/dev/null || ! dpkg-query -W -f='${Status}' ca-certificates 2>/dev/null | grep -q 'install ok installed'; then
    apt-get update -y
    apt-get install -y ca-certificates curl
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

curl -fsSL --connect-timeout 10 --max-time 60 --retry 2 \
    https://build-scripts.immortalwrt.org/init_build_environment.sh \
    -o "$tmp/init.sh"

sed -i -E '/^[[:blank:]]*apt full-upgrade -y /d' "$tmp/init.sh"

# Launchpad PPA can transiently return 503; retry the Go install with a fresh
# apt update instead of failing the whole job.
python3 - "$tmp/init.sh" <<'PY'
import sys

path = sys.argv[1]
with open(path) as fh:
    text = fh.read()

old = "\tapt install -y $BPO_FLAG golang-1.27-go\n"
new = (
    "\tfor _golang_try in 1 2 3 4 5; do\n"
    "\t\tapt-get update -y || true\n"
    "\t\tapt install -y $BPO_FLAG golang-1.27-go && break\n"
    "\t\tsleep 20\n"
    "\tdone\n"
    "\tif ! dpkg -s golang-1.27-go >/dev/null 2>&1; then\n"
    "\t\tapt install -y $BPO_FLAG golang-1.27-go\n"
    "\tfi\n"
)
if old not in text:
    raise SystemExit("golang install line not found in init.sh")
with open(path, "w") as fh:
    fh.write(text.replace(old, new, 1))
PY

TMPDIR="$tmp" bash -e "$tmp/init.sh"
apt-get install -y dos2unix libfuse-dev
if ! command -v rustup >/dev/null 2>&1; then
    if ! apt-get install -y rustup; then
        echo "Warning: rustup could not be installed; Rust host source-build fallback will be used." >&2
    fi
fi

for tool in gcc g++ clang llvm-config llc llvm-strip go node yarn gh ccache upx padjffs2 po2lmo; do
    command -v "$tool" >/dev/null || { echo "Missing WRT build tool: $tool" >&2; exit 1; }
done
if command -v rustup >/dev/null 2>&1 && rustup --version; then
    :
else
    echo "Warning: rustup is unavailable; Rust host source-build fallback will be used." >&2
fi
llvm-config --version
apt-get clean
