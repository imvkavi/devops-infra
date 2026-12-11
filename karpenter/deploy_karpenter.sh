#!/usr/bin/env bash

deploy_karpenter() {
  set -euo pipefail

  if [[ $# -ne 5 ]]; then
    echo "Usage: deploy_karpenter <cluster-name> <region> <version> <arn> <namespace>" >&2
    return 2
  fi

  local CLUSTER_NAME="$1"
  local AWS_REGION="$2"
  local KARPENTER_VERSION="$3"
  local KARPENTER_CONTROLLER_ROLE_ARN="$4"
  local KARPENTER_NAMESPACE="$5"

  #create an EKS kubeconfig

  #Deploy karpenter using helm
  helm upgrade --install karpenter \
      oci://public.ecr.aws/karpenter/karpenter \
      --version "${KARPENTER_VERSION}" \
      --namespace "${KARPENTER_NAMESPACE}" \
      --create-namespace \
      --set settings.clusterName="${CLUSTER_NAME}" \
      --set serviceAccount.annotations."eks\.amazonaws\.com/role-arn"="${KARPENTER_CONTROLLER_ROLE_ARN}" \
      --set settings.interruptionQueue=${CLUSTER_NAME} \
      --wait
}

deploy_karpenter "$@"