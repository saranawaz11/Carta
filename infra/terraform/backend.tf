terraform {
  backend "s3" {
    bucket       = "carta-tfstate-<account-id>-us-east-1"
    key          = "carta/terraform.tfstate"
    region       = "us-east-1"
    use_lockfile = true
    encrypt      = true
  }
}