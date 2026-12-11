#!/usr/bin/env bash
setup_karpenter() {
    if [[ $# -ne 1 ]]; then
        echo "Usage: setup_karpenter <cluster-name>" >&2
        return 2
    fi

    local CLUSTER_NAME="$1"

    #tagging subnets for karpenter discovery
    for NODEGROUP in $(aws eks list-nodegroups --cluster-name "${CLUSTER_NAME}" --query 'nodegroups' --output text); do
        aws ec2 create-tags \
            --tags "Key=karpenter.sh/discovery,Value=${CLUSTER_NAME}" \
            --resources $(aws eks describe-nodegroup --cluster-name "${CLUSTER_NAME}" \
            --nodegroup-name "${NODEGROUP}" --query 'nodegroup.subnets' --output text )
    done

    #tagging security group for karpenter discovery
    NODEGROUP=$(aws eks list-nodegroups --cluster-name "${CLUSTER_NAME}" \
        --query 'nodegroups[0]' --output text)

    SECURITY_GROUPS=$(aws eks describe-cluster \
        --name "${CLUSTER_NAME}" --query "cluster.resourcesVpcConfig.clusterSecurityGroupId" --output text)


    aws ec2 create-tags \
        --tags "Key=karpenter.sh/discovery,Value=${CLUSTER_NAME}" \
        --resources "${SECURITY_GROUPS}"

}

setup_karpenter "$@"