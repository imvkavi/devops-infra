provider "aws" {
  region = "us-east-1"
}

module "s3" {
  source = "../modules/s3"

  bucket_name    = "kavi-tf-backend"
  aws_region     = "us-east-1"
  dynamodb_table = "kavi-tf-lock"
}

output "bucket_name" {
  value = module.s3.bucket_name
}

output "bucket_arn" {
  value = module.s3.bucket_arn
}

output "dynamodb_table_name" {
  value = module.s3.dynamodb_table_name
}

output "dynamodb_table_arn" {
  value = module.s3.dynamodb_table_arn
}