terraform {
  backend "s3" {
    bucket         = "kavi-tf-backend"
    key            = "eks/terraform.tfstate"
    region         = "us-east-1"
    dynamodb_table = "kavi-tf-lock"
    encrypt        = true
  }
}

provider "aws" {
  region = "us-east-1"
}

module "vpc" {
  source = "../../modules/vpc"

  vpc_name = "my-vpc"
}

output "vpc_id" {
  value = module.vpc.vpc_id
}

module "eks" {
  source = "../../modules/eks"

  cluster_name       = "kavi-cluster"
  private_subnet_ids = module.vpc.private_subnet_ids
}

output "cluster_id" {
  value = module.eks.cluster_id
}
