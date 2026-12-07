variable "aws_region" {
  description = "AWS region for the S3 bucket"
  type        = string
  default     = "us-east-1"
}

variable "bucket_name" {
  description = "Globally unique name for the S3 bucket"
  type        = string
  default     = "backend-tf-stfl"
}

variable "dynamodb_table" {
  description = "dynamo db table name"
  type        = string
}