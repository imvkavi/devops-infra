terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
  backend "s3" {
    bucket         = "kavi-tf-backend"
    key            = "ecr/terraform.tfstate"
    region         = "us-east-1"
    use_lockfile   = true
    dynamodb_table = "kavi-tf-lock"
    encrypt        = true
  }
}

provider "aws" {
  region = "us-east-1"
}

module "ecr" {
  source = "../../modules/ecr"

  repository_name      = "kavi-private-app"
  image_tag_mutability = "IMMUTABLE"
  scan_on_push         = true

  tags = {
    Environment = "dev"
    ManagedBy   = "Terraform"
  }
}

output "ecr_repository_url" {
  description = "URL of the private ECR repository"
  value       = module.ecr.repository_url
}

output "ecr_repository_arn" {
  description = "ARN of the private ECR repository"
  value       = module.ecr.repository_arn
}
