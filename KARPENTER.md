# Karpenter Prerequisites and Operations Guide

This guide describes what is required to install, validate, and manage Karpenter in this repository.

## Things to lookout for!

1. tag subnets from tf
2. eks oidc provider attached to iam oidc providers
   eksctl utils associate-iam-oidc-provider --cluster $cluster_name --approve

   aws iam list-open-id-connect-providers #verify eks oidc id

3. have sqs created to match karpenter 'interruptionQueue' (remove from helm values if not needed)
   aws sqs create-queue   --queue-name kavi-cluster   --region us-east-1

4. make sure iam controller role has sqs permissions
5. create service linked role for spot instance aws iam create-service-linked-role --aws-service-name spot.amazonaws.com *mostly onetime op
6. ## update karpenter/nodeClass.yml with the desired cluster name (to be automated)

# addons
  Pod identity agent
  Metrics server for HPA

***** tear down deployments before terraform destroy *****
   kubectl delete deployment <deployment-name>
   remove capabalities on cluster

   
## Repository-specific assumptions

Before running the deployment, the following values must describe the same EKS cluster:

| Value | Repository default | Where to change it |
|---|---|---|
| Cluster name | `kavi-cluster` | Workflow input, Terraform, Karpenter IAM script, node class, node pool discovery tags |
| AWS region | `us-east-1` | Workflow input, Helm deployment, AWS CLI configuration |
| Namespace | `karpenter` | Workflow input, IAM trust policy, Helm service account |
| Service account | `karpenter` | Trust policy subject and Helm deployment |
| Karpenter controller role | `KarpenterControllerRole-<cluster-name>` | Created by `iam.sh` |
| Karpenter node role | `KarpenterNodeRole-<cluster-name>` | Created by `iam.sh` and referenced by `nodeClass.yml` |
| AWS account | Must be obtained dynamically | `karpenter/iam.sh` |

Do not use a different namespace or cluster name for IAM, Helm, discovery tags, and Kubernetes resources.

## 1. EKS cluster prerequisites

- An existing EKS cluster with at least one working worker node.
- Kubernetes nodes for running the Karpenter controller and cluster system workloads.
- A Kubernetes version supported by the selected Karpenter chart and CRD version.
- Private or otherwise routable subnets that can launch EC2 instances.
- NAT or another outbound connectivity mechanism for nodes that need internet access.
- Enough EC2 capacity and Service Quotas for the instance types selected by `NodePool`.
- An AWS region with EC2, IAM, STS, SSM, EKS, and any selected AMI available.

For this repository, a node group or other node source is required to start the Karpenter controller. Karpenter should not be the only mechanism used to run the cluster before it is healthy.

Verify the cluster:

```bash
export CLUSTER_NAME=kavi-cluster
export AWS_REGION=us-east-1

aws eks describe-cluster \
  --name "$CLUSTER_NAME" \
  --region "$AWS_REGION" \
  --query 'cluster.{Status:status,Version:version,Endpoint:endpoint}' \
  --output table

kubectl get nodes
kubectl get pods -A
```

## 2. Required local tools

- AWS CLI v2
- kubectl
- Helm 3
- eksctl
- Bash
- Git and GitHub Actions runner access
- Terraform 1.5 or another compatible Terraform version, if Terraform created the cluster

Verify:

```bash
aws --version
kubectl version --client
helm version
eksctl version
```

Configure the AWS CLI or GitHub Actions credentials for an identity that can create and update:

- EKS cluster resources
- IAM roles and policies
- IAM OIDC providers
- EC2 tags and security groups
- Subnet tags
- SSM parameters
- Kubernetes resources
- Optional SQS interruption infrastructure

## 3. IAM and IRSA prerequisites

### Cluster OIDC provider

The cluster must have an IAM OIDC provider registered. Get the issuer:

```bash
OIDC_URL=$(aws eks describe-cluster \
  --name "$CLUSTER_NAME" \
  --region "$AWS_REGION" \
  --query 'cluster.identity.oidc.issuer' \
  --output text)

echo "$OIDC_URL"
```

Associate the provider:

```bash
eksctl utils associate-iam-oidc-provider \
  --cluster "$CLUSTER_NAME" \
  --region "$AWS_REGION" \
  --approve
```

Confirm providers:

```bash
aws iam list-open-id-connect-providers --output table
```

### Controller service account

The Karpenter controller uses IRSA with:

- Service account name: `karpenter`
- Namespace: `karpenter`
- Subject: `system:serviceaccount:karpenter:karpenter`
- Audience: `sts.amazonaws.com`

The controller role trust policy must reference:

- The AWS account ID
- The cluster OIDC provider host
- The exact controller service account subject

The repository script creates or updates:

```text
KarpenterControllerRole-<cluster-name>
```

Do not hardcode an AWS account ID. The script should obtain it before creating the trust policy:

```bash
AWS_ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
```

### Controller role permissions

The controller role needs permissions for EC2 instance and lifecycle APIs, SSM, Pricing, EKS cluster description, IAM instance-profile operations, and `iam:PassRole` for the node role.

The minimum repository setup is managed by `karpenter/iam.sh`. Review the final controller policy against your organization's security requirements before using it in production.

### Node role

The script creates:

```text
KarpenterNodeRole-<cluster-name>
```

The node role must allow the EC2 service to assume it and have:

- `AmazonEKSWorkerNodePolicy`
- `AmazonEKS_CNI_Policy`
- `AmazonEC2ContainerRegistryPullOnly`
- `AmazonSSMManagedInstanceCore`

The controller role must pass this role to EC2:

```json
"Action": "iam:PassRole"
```

### Node authentication

For this repository, map the node role into the Kubernetes `aws-auth` ConfigMap using eksctl:

```bash
NODE_ROLE_ARN=$(aws iam get-role \
  --role-name "KarpenterNodeRole-${CLUSTER_NAME}" \
  --query 'Role.Arn' \
  --output text)

eksctl create iamidentitymapping \
  --cluster "$CLUSTER_NAME" \
  --region "$AWS_REGION" \
  --arn "$NODE_ROLE_ARN" \
  --group system:bootstrappers \
  --group system:nodes \
  --username 'system:node:{{EC2PrivateDNSName}}' \
  --no-duplicate-arns
```

Verify:

```bash
kubectl get configmap aws-auth -n kube-system -o yaml
```

## 4. Network discovery prerequisites

All subnets and security groups selected by `EC2NodeClass` must have matching discovery tags.

Required tag:

```text
Key: karpenter.sh/discovery
Value: <cluster-name>
```

Tag the subnets used by the EKS node groups:

```bash
for NODEGROUP in $(aws eks list-nodegroups --cluster-name "$CLUSTER_NAME" --query 'nodegroups' --output text); do
  SUBNETS=$(aws eks describe-nodegroup \
    --cluster-name "$CLUSTER_NAME" \
    --nodegroup-name "$NODEGROUP" \
    --query 'nodegroup.subnets' \
    --output text)

  aws ec2 create-tags \
    --tags "Key=karpenter.sh/discovery,Value=${CLUSTER_NAME}" \
    --resources $SUBNETS
done
```

Tag the cluster security group:

```bash
CLUSTER_SG=$(aws eks describe-cluster \
  --name "$CLUSTER_NAME" \
  --query 'cluster.resourcesVpcConfig.clusterSecurityGroupId' \
  --output text)

aws ec2 create-tags \
  --tags "Key=karpenter.sh/discovery,Value=${CLUSTER_NAME}" \
  --resources "$CLUSTER_SG"
```

Use `karpenter/set_karpenter.sh` to repeat this repository-specific tagging process:

```bash
cd karpenter
chmod +x set_karpenter.sh
./set_karpenter.sh "$CLUSTER_NAME"
```

The selected subnets must:

- Exist in the cluster region
- Have sufficient available IP addresses
- Be able to reach the EKS API, NAT gateway or egress, registry endpoints, and AWS endpoints
- Match the zones and AZ requirements in `NodePool`

The node security group must allow required cluster networking and node-to-node traffic.

## 5. Install order

Run the operations in this order:

1. Deploy or verify the EKS cluster.
2. Create a base node group or other node source.
3. Associate the EKS IAM OIDC provider.
4. Create the controller and node IAM roles.
5. Tag subnets and security groups.
6. Map the node role to `aws-auth`.
7. Install Karpenter CRDs.
8. Install the Karpenter Helm chart.
9. Wait for the controller deployment to become ready.
10. Apply `nodeClass.yml`.
11. Apply `nodePool.yml`.
12. Deploy a test workload and verify node provisioning.

### Create IAM resources

```bash
cd karpenter
chmod +x iam.sh
./iam.sh "$CLUSTER_NAME" "$AWS_REGION" karpenter
```

This creates:

```text
KarpenterNodeRole-<cluster-name>
KarpenterControllerRole-<cluster-name>
```

### Install CRDs

```bash
helm upgrade --install karpenter-crd \
  oci://public.ecr.aws/karpenter/karpenter-crd \
  --version "1.15.4" \
  --namespace karpenter \
  --create-namespace \
  --wait
```

Use one chart and CRD version for Karpenter. Do not mix chart releases and CRD generations.

### Install the chart

Retrieve the controller role and install Karpenter:

```bash
CONTROLLER_ROLE_ARN=$(aws iam get-role \
  --role-name "KarpenterControllerRole-${CLUSTER_NAME}" \
  --query 'Role.Arn' \
  --output text)

cd karpenter
chmod +x deploy_karpenter.sh
./deploy_karpenter.sh \
  "$CLUSTER_NAME" \
  "$AWS_REGION" \
  "1.15.4" \
  "$CONTROLLER_ROLE_ARN" \
  karpenter
```

The Helm deployment must set:

- `settings.clusterName=$CLUSTER_NAME`
- `serviceAccount.annotations.eks.amazonaws.com/role-arn=$CONTROLLER_ROLE_ARN`
- Namespace `karpenter`

## 6. EC2NodeClass prerequisites

The repository's `karpenter/nodeClass.yml` requires:

```yaml
spec:
  role: KarpenterNodeRole-kavi-cluster
  amiSelectorTerms:
    - alias: al2023@latest
  subnetSelectorTerms:
    - tags:
        karpenter.sh/discovery: kavi-cluster
  securityGroupSelectorTerms:
    - tags:
        karpenter.sh/discovery: kavi-cluster
```

Before applying it:

- Replace `kavi-cluster` with the real cluster name.
- Replace `KarpenterNodeRole-kavi-cluster` with the actual role name.
- Confirm the selected AL2023 AMI is supported by the cluster and region.
- Confirm at least one subnet and one security group match each selector.
- Confirm the node role exists and is in the Kubernetes `aws-auth` ConfigMap.

Apply:

```bash
kubectl apply -f karpenter/nodeClass.yml
kubectl get ec2nodeclass default -o yaml
```

## 7. NodePool prerequisites

The repository's `karpenter/nodePool.yml` selects:

- AMD64 Linux nodes
- Spot capacity
- `c`, `m`, and `t` instance categories
- Instance generations greater than 2
- CPU limit of 1000 total CPUs
- Consolidation when nodes are empty or underutilized
- Consolidation after one minute
- 30-day node expiration

Confirm these requirements match cost and availability constraints. For a test environment, Spot interruption risk may require non-Spot capacity or a backup node pool. Confirm Spot capacity exists in your subnets and regions.

Apply:

```bash
kubectl apply -f karpenter/nodePool.yml
kubectl get nodepool default -o yaml
kubectl get nodepool default -o jsonpath='{.status.conditions}'
```

## 8. Interruption and event handling

The Helm script sets `settings.interruptionQueue=${CLUSTER_NAME}`. For interruption handling to be effective, the queue and EventBridge or equivalent event wiring must exist and match Karpenter's expected setup. The interruption queue permissions must also be included in the controller role if used.

Without interruption handling:

- Spot interruption recovery is less timely.
- Scheduled maintenance and rebalance events may not be visible to Karpenter.
- Capacity is still provisioned and deleted based on ordinary scheduling and disruption behavior.

Before relying on the interruption queue, verify it exists and is configured for the selected Karpenter version.

## 9. Post-install validation

### Kubernetes resources

```bash
kubectl get deployment,pod,sa -n karpenter
kubectl get ec2nodeclass,nodepool
kubectl get nodes
```

### Controller readiness and logs

```bash
kubectl rollout status deployment/karpenter -n karpenter
kubectl logs -n karpenter deployment/karpenter --tail=100
```

A successful controller normally has no token-refresh or `ec2 api connectivity check` errors.

### IRSA validation

```bash
kubectl get sa karpenter -n karpenter -o yaml
kubectl exec -n karpenter deployment/karpenter -- env | grep -E 'AWS_ROLE_ARN|AWS_WEB_IDENTITY_TOKEN_FILE'
```

The pod environment must contain:

- `AWS_ROLE_ARN` for `KarpenterControllerRole-<cluster-name>`
- `AWS_WEB_IDENTITY_TOKEN_FILE` for the projected IRSA token

Do not print or store the token file contents.

### EC2 connectivity

Search controller logs for successful startup and EC2 connectivity. If `DescribeInstanceTypes` fails with `InvalidIdentityToken`, recheck:

- OIDC provider registration
- OIDC provider host
- AWS account ID
- Controller trust policy subject
- Controller service account annotation
- Helm release namespace and service account name
- Pod restart after changing the service account

After modifying IRSA:

```bash
kubectl rollout restart deployment/karpenter -n karpenter
kubectl rollout status deployment/karpenter -n karpenter
```

### Provisioning test

Use a workload that requests resources unavailable on the existing nodes. The NodePool limits are in CPU, while pod requests determine scheduling pressure.

```bash
kubectl create deployment karpenter-test --image=nginx --replicas=5
kubectl get pods -o wide -w
kubectl get nodes -w
```

Clean up:

```bash
kubectl delete deployment karpenter-test
kubectl get nodes
```

Consolidation, expiration, or pod termination may take several minutes.

## 10. GitHub Actions workflow prerequisites

The repository workflow `.github/workflows/karpenter.yml` requires:

- `workflow_dispatch` permission
- AWS access-key or role credentials available as repository secrets
- A writable runner for Helm, eksctl, and kubectl
- Cluster name matching the Terraform cluster
- AWS region matching the cluster region
- Namespace `karpenter`
- A supported Karpenter chart version

Required workflow inputs:

- `cluster_name`
- `aws_region`
- `karpenter_namespace`
- `karpenter_version`

The workflow depends on these steps being complete:

1. Create IAM roles
2. Tag subnets and security groups
3. Update node authentication
4. Install CRDs
5. Install and configure Karpenter
6. Apply `nodeClass.yml` and `nodePool.yml`

## 11. Production readiness checklist

- [ ] Karpenter chart and CRD versions match and are supported by the cluster
- [ ] Karpenter controller runs on a base node that it cannot accidentally terminate
- [ ] Pod disruption budgets protect critical workloads
- [ ] The cluster has non-Karpenter or stable capacity if autoscaler bootstrap capacity is unavailable
- [ ] OIDC provider and controller trust policy are correct
- [ ] Controller policy is reviewed and scoped where possible
- [ ] Node role is mapped in `aws-auth`
- [ ] Subnets have enough IP addresses and outbound connectivity
- [ ] Security groups allow node and pod networking
- [ ] Node and pod resource requests reflect real requirements
- [ ] Spot and On-Demand limits are understood
- [ ] EC2 and subnet Service Quotas are sufficient
- [ ] NodePool CPU, memory, instance, and disruption limits match business needs
- [ ] Interruption queue and event wiring are configured if enabled
- [ ] Monitoring alerts exist for pending pods, unschedulable nodes, and controller errors
- [ ] Backup and rollback procedures are documented

## 12. Upgrades

Before an upgrade:

1. Read the release compatibility and migration notes.
2. Update CRDs first.
3. Upgrade the Helm chart to the same compatible version.
4. Compare existing `EC2NodeClass` and `NodePool` schemas.
5. Back up the cluster resources and Helm values.
6. Test controller startup and node provisioning.

Use the same version for CRDs and the Helm chart:

```bash
helm list -n karpenter
helm get values karpenter -n karpenter
kubectl get crd | grep karpenter
```

## 13. Uninstallation and cleanup

Delete workloads that depend on Karpenter first. Remove Karpenter-managed nodes carefully and verify pending workloads can run on existing nodes.

```bash
kubectl delete -f karpenter/nodePool.yml
kubectl delete -f karpenter/nodeClass.yml
helm uninstall karpenter -n karpenter
helm uninstall karpenter-crd -n karpenter
kubectl delete namespace karpenter
```

Then remove repository-created AWS resources if no longer needed:

- `KarpenterControllerRole-<cluster-name>`
- `KarpenterControllerRole-<cluster-name>` inline policy
- `KarpenterNodeRole-<cluster-name>`
- Attached node-role managed policies
- `aws-auth` node-role mapping
- Discovery tags
- Interruption queue and EventBridge resources, if created

Delete resources only after confirming they are not shared with other clusters or workloads.

## 14. Troubleshooting checklist

| Symptom | Check |
|---|---|
| `InvalidIdentityToken` | OIDC provider, account ID, trust subject, service account annotation, pod restart |
| EC2 API connectivity failure | Controller role permissions and AWS credentials |
| No EC2NodeClass | CRDs, API version, YAML schema, resource conditions |
| No NodePool capacity | CPU limits, instance requirements, Spot availability, quotas |
| Nodes fail to join | Node role mapping, subnets, routing, security groups, AMI compatibility |
| Pods remain pending | Pod scheduling constraints, node capacity, taints, topology, PDBs |
| Nodes not terminating | Pod blockers, PDBs, consolidation settings, finalizers, controller logs |
| Subnet or security group not found | `karpenter.sh/discovery` tags and exact cluster name |
| Helm cannot assume the role | Namespace/service account annotation and trust policy mismatch |
