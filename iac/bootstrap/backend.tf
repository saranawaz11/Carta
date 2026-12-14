terraform {
  backend "s3" {
    bucket       = "carta-studio-lab-tfstate-912243546242-us-east-1"
    key          = "bootstrap/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}