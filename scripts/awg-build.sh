#!/usr/bin/env bash
# Изолированная сборка официальных исходников, без замены системного Go.
set -euo pipefail
dest=/usr/local/lib/routekit-awg
version=3.1.20261116-3.1.20260812
if [[ -x $dest/awg && -x $dest/amneziawg-go && -f $dest/$version ]]; then exit 0; fi
arch=$(dpkg --print-architecture)
case "$arch" in
  amd64) sha=174b28eaedab04ef98bf14ee72d24122d14f66fcde618c76028b61d9f88fff91 ;;
  arm64) sha=6646f0fca41f88090aef3ebbfc2b93a80b33c329f16f8a140302809eea0ebbdb ;;
  *) echo "Unsupported architecture: $arch" >&2; exit 1 ;;
esac
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
fetch() {
  curl -fsSL --retry 3 "$1" -o source.tgz
  echo "$2  source.tgz" | sha256sum -c -
  tar -xzf source.tgz --no-same-owner
}
base=https://codeload.github.com/amnezia-vpn
fetch "https://go.dev/dl/go1.27.5.linux-$arch.tar.gz" "$sha"
fetch "$base/amneziawg-go/tar.gz/refs/tags/v3.1.20261116" 5390f79949b9972669d006de95778ea9883fc16f7712a8b9ebfe63f96b52cf57
fetch "$base/amneziawg-tools/tar.gz/refs/tags/v3.1.20260812" dbd8ce0748d835d18f30bb76720246b7bfc80bd09cd17c379b1c59f683a18493
export GOPATH="$tmp/gopath" GOCACHE="$tmp/cache" GOMAXPROCS=1 GOMEMLIMIT=300MiB
(cd amneziawg-go-* && CGO_ENABLED=0 "$tmp/go/bin/go" build -mod=readonly -o "$tmp/amneziawg-go" .)
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
apt-get update -qq
apt-get install -y -qq --no-install-recommends gcc make libc6-dev libmnl-dev
make -s -C amneziawg-tools-*/src
install -d "$dest"
install -m755 amneziawg-tools-*/src/wg "$dest/awg"
install -m755 amneziawg-go "$dest/"
touch "$dest/$version"
