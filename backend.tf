terraform {
  required_version = ">= 1.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  backend "s3" {
    bucket         = "trubit-candidate-tfstate-bucket"
    key            = "assessment.tfstate"
    region         = "us-east-2"
  }
}
