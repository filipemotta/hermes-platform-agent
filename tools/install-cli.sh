#!/usr/bin/env bash
# Downloads the pinned CLIs the lab uses on your machine into ./bin (gitignored),
# each one checked against a SHA-256 pinned here. Idempotent. No sudo, nothing
# outside ./bin. Supports darwin/linux on arm64/amd64.
# Docker is the only prerequisite that is not downloaded.
set -euo pipefail

KUBECTL_VERSION="v1.36.1"
KIND_VERSION="v0.32.0"
sha_of() {
  case "$1" in
    kubectl-darwin-amd64) echo b4973e90ebb00537d735b63d6f8293c1959156e6ff435f6a43c08aeaa1a2e7d7 ;;
    kubectl-darwin-arm64) echo 9092778abaef3079449da4cd70ded0e4be112480c93efcdeace3155968d1d133 ;;
    kubectl-linux-amd64) echo 629d3f410e09bf49b64ae7079f7f0bda1191efed311f7d37fdbab0ad5b0ec2b7 ;;
    kubectl-linux-arm64) echo 59f7ee8e477fae658447607dc3c8790ac17a1b016c01c622c12070e969e2d4e7 ;;
    kind-darwin-amd64) echo 295ac6d0d634c9819c9907df45e3017d1f13166bd13c3404c45e79f7faa47498 ;;
    kind-darwin-arm64) echo dca67911095a110c2b5c36e26df6cac860c602033e456c0db47be498cdef1ebb ;;
    kind-linux-amd64) echo 50030de23cf40a18505f20426f6a8506bedf13c6e509244bd1fa9463721b0f54 ;;
    kind-linux-arm64) echo b92cd615e97585de8ddade28ed5cd7feb4248d717c233eea5b03c37298900f5d ;;
  esac
}

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "${REPO_ROOT}/tools/fetch.sh"
BIN="${REPO_ROOT}/bin"
mkdir -p "${BIN}"
case "$(uname -s)" in
  Darwin) os="darwin" ;;
  Linux) os="linux" ;;
  *) echo "unsupported OS: $(uname -s)" >&2; exit 1 ;;
esac
case "$(uname -m)" in
  arm64|aarch64) arch="arm64" ;;
  x86_64|amd64) arch="amd64" ;;
  *) echo "unsupported arch: $(uname -m)" >&2; exit 1 ;;
esac

fetch "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/${os}/${arch}/kubectl" "$(sha_of "kubectl-${os}-${arch}")" "${BIN}/kubectl"
fetch "https://github.com/kubernetes-sigs/kind/releases/download/${KIND_VERSION}/kind-${os}-${arch}" "$(sha_of "kind-${os}-${arch}")" "${BIN}/kind"
chmod +x "${BIN}/kubectl" "${BIN}/kind"
KUBECONFIG=/dev/null "${BIN}/kubectl" version --client | sed -n 1p
"${BIN}/kind" version
