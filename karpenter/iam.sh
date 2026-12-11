#!/usr/bin/env bash

setup_karpenter_iam() {
  set -euo pipefail

  if [[ $# -ne 2 ]]; then
    echo "Usage: setup_karpenter_iam <cluster-name> <region>" >&2
    return 2
  fi

  local CLUSTER_NAME="$1"
  local AWS_REGION="$2"
  local KARPENTER_NAMESPACE="karpenter"
  local AWS_PARTITION="aws"
  local AWS_ACCOUNT_ID="887762371865" # Replace with your AWS account ID
  local OIDC_ENDPOINT
  local OIDC_HOST
  local NODE_ROLE_ARN
  local work_dir

  #AWS_ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
  OIDC_ENDPOINT="$(aws eks describe-cluster --region "${AWS_REGION}" --name "${CLUSTER_NAME}" --query 'cluster.identity.oidc.issuer' --output text)"
  OIDC_HOST="${OIDC_ENDPOINT#*//}"
  work_dir="$(mktemp -d)"
  trap 'rm -rf "${work_dir}"' RETURN

  cat > "${work_dir}/node-trust-policy.json" <<'EOF'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {"Service": "ec2.amazonaws.com"},
      "Action": "sts:AssumeRole"
    }
  ]
}
EOF

  if ! aws iam get-role --role-name "KarpenterNodeRole-${CLUSTER_NAME}" >/dev/null 2>&1; then
    aws iam create-role \
      --region "${AWS_REGION}" \
      --role-name "KarpenterNodeRole-${CLUSTER_NAME}" \
      --assume-role-policy-document "file://${work_dir}/node-trust-policy.json"
  fi
  
  NODE_ROLE_ARN="$(
    aws iam get-role \
      --region "${AWS_REGION}" \
      --role-name "KarpenterNodeRole-${CLUSTER_NAME}" \
      --query 'Role.Arn' \
      --output text
  )"

  if [[ -z "${NODE_ROLE_ARN}" || "${NODE_ROLE_ARN}" == "None" ]]; then
    echo "Failed to retrieve ARN for KarpenterNodeRole-${CLUSTER_NAME}" >&2
    return 1
  fi

  echo "Karpenter Node Role ARN: ${NODE_ROLE_ARN}"
  echo "nodeRoleArn=${NODE_ROLE_ARN}" >> "${GITHUB_OUTPUT}"
  
  local policy_arn
  for policy_arn in \
    "arn:${AWS_PARTITION}:iam::aws:policy/AmazonEKSWorkerNodePolicy" \
    "arn:${AWS_PARTITION}:iam::aws:policy/AmazonEKS_CNI_Policy" \
    "arn:${AWS_PARTITION}:iam::aws:policy/AmazonEC2ContainerRegistryPullOnly" \
    "arn:${AWS_PARTITION}:iam::aws:policy/AmazonSSMManagedInstanceCore"; do
    aws iam attach-role-policy \
      --region "${AWS_REGION}" \
      --role-name "KarpenterNodeRole-${CLUSTER_NAME}" \
      --policy-arn "${policy_arn}" >/dev/null
  done

  cat > "${work_dir}/controller-trust-policy.json" <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Federated": "arn:${AWS_PARTITION}:iam::${AWS_ACCOUNT_ID}:oidc-provider/${OIDC_HOST}"
      },
      "Action": "sts:AssumeRoleWithWebIdentity",
      "Condition": {
        "StringEquals": {
          "${OIDC_HOST}:aud": "sts.amazonaws.com",
          "${OIDC_HOST}:sub": "system:serviceaccount:${KARPENTER_NAMESPACE}:karpenter"
        }
      }
    }
  ]
}
EOF

  if ! aws iam get-role --role-name "KarpenterControllerRole-${CLUSTER_NAME}" >/dev/null 2>&1; then
    aws iam create-role \
      --region "${AWS_REGION}" \
      --role-name "KarpenterControllerRole-${CLUSTER_NAME}" \
      --assume-role-policy-document "file://${work_dir}/controller-trust-policy.json"
  else
    aws iam update-assume-role-policy \
      --region "${AWS_REGION}" \
      --role-name "KarpenterControllerRole-${CLUSTER_NAME}" \
      --policy-document "file://${work_dir}/controller-trust-policy.json"
  fi

  cat > "${work_dir}/controller-policy.json" <<EOF
{
  "Statement": [
    {
      "Action": [
        "ssm:GetParameter", "ec2:DescribeImages", "ec2:RunInstances",
        "ec2:DescribeSubnets", "ec2:DescribeSecurityGroups",
        "ec2:DescribeLaunchTemplates", "ec2:DescribeInstances",
        "ec2:DescribeInstanceTypes", "ec2:DescribeInstanceTypeOfferings",
        "ec2:DescribeAvailabilityZones", "ec2:DeleteLaunchTemplate",
        "ec2:CreateTags", "ec2:CreateLaunchTemplate", "ec2:CreateFleet",
        "ec2:DescribeSpotPriceHistory", "pricing:GetProducts"
      ],
      "Effect": "Allow",
      "Resource": "*",
      "Sid": "Karpenter"
    },
    {
      "Action": ["ec2:TerminateInstances", "ec2:RebootInstances"],
      "Condition": {
        "StringLike": {"ec2:ResourceTag/karpenter.sh/nodepool": "*"}
      },
      "Effect": "Allow",
      "Resource": "*",
      "Sid": "ConditionalEC2Termination"
    },
    {
      "Effect": "Allow",
      "Action": "iam:PassRole",
      "Resource": "arn:${AWS_PARTITION}:iam::${AWS_ACCOUNT_ID}:role/KarpenterNodeRole-${CLUSTER_NAME}",
      "Sid": "PassNodeIAMRole"
    },
    {
      "Effect": "Allow",
      "Action": "eks:DescribeCluster",
      "Resource": "arn:${AWS_PARTITION}:eks:${AWS_REGION}:${AWS_ACCOUNT_ID}:cluster/${CLUSTER_NAME}",
      "Sid": "EKSClusterEndpointLookup"
    },
    {
      "Sid": "AllowScopedInstanceProfileCreationActions",
      "Effect": "Allow",
      "Resource": "*",
      "Action": ["iam:CreateInstanceProfile"],
      "Condition": {
        "StringEquals": {
          "aws:RequestTag/kubernetes.io/cluster/${CLUSTER_NAME}": "owned",
          "aws:RequestTag/topology.kubernetes.io/region": "${AWS_REGION}"
        },
        "StringLike": {"aws:RequestTag/karpenter.k8s.aws/ec2nodeclass": "*"}
      }
    },
    {
      "Sid": "AllowScopedInstanceProfileTagActions",
      "Effect": "Allow",
      "Resource": "*",
      "Action": ["iam:TagInstanceProfile"],
      "Condition": {
        "StringEquals": {
          "aws:ResourceTag/kubernetes.io/cluster/${CLUSTER_NAME}": "owned",
          "aws:ResourceTag/topology.kubernetes.io/region": "${AWS_REGION}",
          "aws:RequestTag/kubernetes.io/cluster/${CLUSTER_NAME}": "owned",
          "aws:RequestTag/topology.kubernetes.io/region": "${AWS_REGION}"
        },
        "StringLike": {
          "aws:ResourceTag/karpenter.k8s.aws/ec2nodeclass": "*",
          "aws:RequestTag/karpenter.k8s.aws/ec2nodeclass": "*"
        }
      }
    },
    {
      "Sid": "AllowScopedInstanceProfileActions",
      "Effect": "Allow",
      "Resource": "*",
      "Action": [
        "iam:AddRoleToInstanceProfile",
        "iam:RemoveRoleFromInstanceProfile",
        "iam:DeleteInstanceProfile"
      ],
      "Condition": {
        "StringEquals": {
          "aws:ResourceTag/kubernetes.io/cluster/${CLUSTER_NAME}": "owned",
          "aws:ResourceTag/topology.kubernetes.io/region": "${AWS_REGION}"
        },
        "StringLike": {"aws:ResourceTag/karpenter.k8s.aws/ec2nodeclass": "*"}
      }
    },
    {
      "Sid": "AllowInstanceProfileReadActions",
      "Effect": "Allow",
      "Resource": "*",
      "Action": "iam:GetInstanceProfile"
    },
    {
      "Sid": "AllowUnscopedInstanceProfileListAction",
      "Effect": "Allow",
      "Resource": "*",
      "Action": "iam:ListInstanceProfiles"
    }
  ],
  "Version": "2012-10-17"
}
EOF

  aws iam put-role-policy \
    --region "${AWS_REGION}" \
    --role-name "KarpenterControllerRole-${CLUSTER_NAME}" \
    --policy-name "KarpenterControllerPolicy-${CLUSTER_NAME}" \
    --policy-document "file://${work_dir}/controller-policy.json"


  echo "Karpenter IAM setup complete for ${CLUSTER_NAME} in ${AWS_REGION}"
}

setup_karpenter_iam "$@"
