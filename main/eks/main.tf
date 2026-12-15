terraform {
  required_version = ">= 1.10.0, < 2.0.0"

  backend "s3" {
    bucket         = "kavi-tf-backend"
    key            = "eks/terraform.tfstate"
    region         = "us-east-1"
    use_lockfile   = true
    #dynamodb_table = "kavi-tf-lock"
    encrypt        = true
  }
}

provider "aws" {
  region = "us-east-1"
}

module "vpc" {
  source = "../../modules/vpc"

  vpc_name = var.vpc_name
  cluster_name = var.cluster_name
}

output "vpc_id" {
  value = module.vpc.vpc_id
}

module "eks" {
  source = "../../modules/eks"

  cluster_name       = var.cluster_name
  private_subnet_ids = module.vpc.private_subnet_ids
}

output "cluster_id" {
  value = module.eks.cluster_id
}
