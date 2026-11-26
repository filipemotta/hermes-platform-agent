#!/usr/bin/env bash
# Downloads Terraform into ./bin (gitignored) for validate.sh on Linux machines
# without it, such as CI runners. Same version and SHA-256 pins as
# tools/build-tools-image.sh, which puts Terraform in the lab's tools image.
set -euo pipefail
TERRAFORM_VERSION="1.17.2"
case "$(uname -m)" in
  x86_64|amd64) arch=amd64; sha=e6f16b2f0b137ee5729caa8c4e79a3bae4ee261acd198a1fcfa8584a6296605b ;;
  arm64|aarch64) arch=arm64; sha=858e08c181a76b6b223e8c767a8e983922eebe2d062db949a2de66ce040c368c ;;
  *) echo "unsupported arch: $(uname -m)" >&2; exit 1 ;;
esac
[ "$(uname -s)" = Linux ] || { echo "Linux only; on macOS: brew install terraform" >&2; exit 1; }
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "${REPO_ROOT}/tools/fetch.sh"
BIN="${REPO_ROOT}/bin"
mkdir -p "${BIN}"
fetch "https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/terraform_${TERRAFORM_VERSION}_linux_${arch}.zip" \
  "${sha}" "${BIN}/terraform.zip"
python3 -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extract("terraform", sys.argv[2])' "${BIN}/terraform.zip" "${BIN}"
chmod +x "${BIN}/terraform"
"${BIN}/terraform" version | sed -n 1p
