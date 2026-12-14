variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "project" {
  type    = string
  default = "carta-studio-lab"
}

variable "image_names" {
  type    = set(string)
  default = ["frontend", "backend"]
}