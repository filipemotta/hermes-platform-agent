#!/usr/bin/env bash
# Usage: build-tools-image.sh <image tag> <work directory> <arch: amd64|arm64>
# kubectl, terraform and the hashicorp/kubernetes provider (as a filesystem
# mirror, so `terraform init` needs no network) in one small image.
set -euo pipefail
IMAGE="$1"
DIR="$2"
ARCH="$3"

KUBECTL_VERSION="v1.36.1"
TERRAFORM_VERSION="1.17.2"
PROVIDER_VERSION="3.5.0"
case "${ARCH}" in
  amd64)
    KUBECTL_SHA=629d3f410e09bf49b64ae7079f7f0bda1191efed311f7d37fdbab0ad5b0ec2b7
    TERRAFORM_SHA=e6f16b2f0b137ee5729caa8c4e79a3bae4ee261acd198a1fcfa8584a6296605b
    PROVIDER_SHA=7a21a78283d6b7817a91c2e845873a36573b0328816fca30b6459a541c47561c ;;
  arm64)
    KUBECTL_SHA=59f7ee8e477fae658447607dc3c8790ac17a1b016c01c622c12070e969e2d4e7
    TERRAFORM_SHA=858e08c181a76b6b223e8c767a8e983922eebe2d062db949a2de66ce040c368c
    PROVIDER_SHA=e0a85d2a57df19222b3958f2817fd8b4454be1c4736df0ed916677de4bf8c831 ;;
  *) echo "unsupported arch: ${ARCH}" >&2; exit 1 ;;
esac

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "${HERE}/fetch.sh"
dl="${DIR}/download-${ARCH}"
ctx="${DIR}/context"
rm -rf "${ctx}"
mkdir -p "${dl}" "${ctx}/tools"
fetch "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/${ARCH}/kubectl" "${KUBECTL_SHA}" "${dl}/kubectl"
fetch "https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/terraform_${TERRAFORM_VERSION}_linux_${ARCH}.zip" \
  "${TERRAFORM_SHA}" "${dl}/terraform.zip"
fetch "https://releases.hashicorp.com/terraform-provider-kubernetes/${PROVIDER_VERSION}/terraform-provider-kubernetes_${PROVIDER_VERSION}_linux_${ARCH}.zip" \
  "${PROVIDER_SHA}" "${dl}/provider.zip"

mirror="${ctx}/tools/providers/registry.terraform.io/hashicorp/kubernetes/${PROVIDER_VERSION}/linux_${ARCH}"
mkdir -p "${mirror}"
cp "${dl}/kubectl" "${ctx}/tools/kubectl"
python3 - "${dl}/terraform.zip" "${ctx}/tools" "${dl}/provider.zip" "${mirror}" <<'PY'
import sys, zipfile
zipfile.ZipFile(sys.argv[1]).extract("terraform", sys.argv[2])
zipfile.ZipFile(sys.argv[3]).extractall(sys.argv[4])
PY
cat > "${ctx}/tools/terraform.rc" <<'RC'
provider_installation {
  filesystem_mirror {
    path    = "/tools/providers"
    include = ["registry.terraform.io/hashicorp/kubernetes"]
  }
}
RC
chmod -R a+rX "${ctx}/tools"
find "${ctx}/tools" -type f ! -name '*.txt' ! -name terraform.rc -exec chmod a+x {} +
cp "${HERE}/Dockerfile" "${ctx}/Dockerfile"
for attempt in 1 2 3 4 5; do
  if BUILDX_NO_DEFAULT_ATTESTATIONS=1 docker build -q -t "${IMAGE}" "${ctx}" >/dev/null; then exit 0; fi
  echo "docker build failed (attempt ${attempt}), retrying" >&2
  sleep 5
done
exit 1
