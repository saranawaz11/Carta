terraform {
  backend "s3" {
    bucket       = "carta-tfstate-912243546242-us-east-1"
    key          = "bootstrap/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true # native S3 locking, no DynamoDB
  }
}