terraform {
  required_version = ">= 1.10"

  # Remote state in the bucket described in bootstrap/README.md. The bucket name is not hard-coded (random suffix):
  # it is supplied with terraform init -backend-config="bucket=<bucket name>" (TF_STATE_BUCKET in the pipeline).
  # use_lockfile writes a .tflock object next to the state while an apply runs, so a second run waits (or fails
  # after -lock-timeout) instead of corrupting the state; no DynamoDB table is needed.
  # The key is part of the contract with workshop-infra-db, which reads this state; renaming it breaks that stack.
  backend "s3" {
    key          = "infra-k8s/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }

  # "~> X.Y.0" accepts patch releases only; .terraform.lock.hcl records the exact version and checksums.
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.69.0"
    }
  }
}
