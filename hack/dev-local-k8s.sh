#!/usr/bin/env bash

# Copyright 2026 The Kubernetes Authors.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

###
# LOCAL DEVELOPMENT ONLY. Do not merge the go.mod this script produces.
#
# Points go.mod at a local copy of kubernetes/kubernetes so that Cluster
# Autoscaler can be built against a Kubernetes version whose staging modules
# (k8s.io/api etc.) are not tagged yet, which hack/update-deps.sh needs. Once
# they are, drop the commit that carries this script and its go.mod changes
# and run hack/update-deps.sh <tag> instead.
#
# The argument is either:
#   - a tag or a commit of kubernetes/kubernetes (e.g. v1.38.0-rc.0). It is
#     fetched into .local-deps/kubernetes (untracked), and go.mod refers to it
#     with relative paths. Run the script with the same argument to recreate
#     the directory on another machine.
#   - a path to an existing kubernetes checkout. go.mod then refers to it with
#     absolute paths and only works on this machine.
#
# Besides the Kubernetes modules, two other dependencies have no release that
# builds against Kubernetes 1.38 yet and are worked around here:
#   - sigs.k8s.io/controller-runtime: pinned to a commit on its main branch.
#   - k8s.io/autoscaler/cluster-autoscaler/apis: its generated apply
#     configurations still import structured-merge-diff/v6. A copy with the
#     import rewritten to v7 is created in .local-deps/ (untracked).
#
# Usage: hack/dev-local-k8s.sh <kubernetes tag, commit or path to a checkout>
###

set -o errexit
set -o nounset
set -o pipefail

K8S_REF="${1:?usage: $0 <kubernetes tag, commit or path to a checkout>}"
K8S_REPO="${K8S_REPO:-https://github.com/kubernetes/kubernetes.git}"
K8S_LOCAL_DIR=".local-deps/kubernetes"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

CONTROLLER_RUNTIME_VERSION="${CONTROLLER_RUNTIME_VERSION:-v0.25.1-0.20261126201048-1e19b8e06116}"
APIS_MODULE="k8s.io/autoscaler/cluster-autoscaler/apis"
APIS_LOCAL_DIR=".local-deps/cluster-autoscaler-apis"

if [[ -d "${K8S_REF}" ]]; then
  K8S_DIR="$(cd "${K8S_REF}" && pwd)"
  cd "${REPO_ROOT}"
else
  cd "${REPO_ROOT}"
  if [[ ! -d "${K8S_LOCAL_DIR}/.git" ]]; then
    git init --quiet "${K8S_LOCAL_DIR}"
    git -C "${K8S_LOCAL_DIR}" remote add origin "${K8S_REPO}"
  fi
  git -C "${K8S_LOCAL_DIR}" fetch --quiet --depth 1 origin "${K8S_REF}"
  git -C "${K8S_LOCAL_DIR}" -c advice.detachedHead=false checkout --quiet --detach FETCH_HEAD
  K8S_DIR="./${K8S_LOCAL_DIR}"
fi
export GOFLAGS=-mod=mod

K8S_GO_VERSION="$(sed -n 's/^go \(.*\)$/\1/p' "${K8S_DIR}/go.mod")"
go mod edit -go="${K8S_GO_VERSION}" -godebug "default=go${K8S_GO_VERSION%.*}"

go mod edit -replace="k8s.io/kubernetes=${K8S_DIR}"
STAGING_MODULES=$(sed -n 's|.*k8s.io/\(.*\) => ./staging/src/k8s.io/.*|k8s.io/\1|p' "${K8S_DIR}/go.mod")
for mod in ${STAGING_MODULES}; do
  go mod edit -replace="${mod}=${K8S_DIR}/staging/src/${mod}"
done

go mod edit -replace="sigs.k8s.io/controller-runtime=sigs.k8s.io/controller-runtime@${CONTROLLER_RUNTIME_VERSION}"

APIS_VERSION="$(awk -v mod="${APIS_MODULE}" '$1 == mod { print $2; exit }' go.mod)"
if [[ -z "${APIS_VERSION}" ]]; then
  echo "could not determine the required version of ${APIS_MODULE} from go.mod" >&2
  exit 1
fi
go mod edit -dropreplace="${APIS_MODULE}"
APIS_SRC="$(go mod download -json "${APIS_MODULE}@${APIS_VERSION}" | sed -n 's/.*"Dir": "\(.*\)".*/\1/p')"
rm -rf "${APIS_LOCAL_DIR}"
mkdir -p "$(dirname "${APIS_LOCAL_DIR}")"
cp -R "${APIS_SRC}" "${APIS_LOCAL_DIR}"
chmod -R u+w "${APIS_LOCAL_DIR}"
grep -rl 'structured-merge-diff/v6' "${APIS_LOCAL_DIR}" --include='*.go' \
  | xargs perl -pi -e 's#structured-merge-diff/v6#structured-merge-diff/v7#g'
go mod edit -replace="${APIS_MODULE}=./${APIS_LOCAL_DIR}"

go mod tidy

echo "go.mod now builds against ${K8S_DIR} ($(git -C "${K8S_DIR}" log -1 --format='%h %s' 2>/dev/null || echo unknown))"
