terraform {
  backend "s3" {
    bucket               = "folio-terraform"
    region               = "us-east-1"
    workspace_key_prefix = "folio-rancher/clusters"
    key                  = "terraform.tfstate"
    # S3 native state locking (Terraform >= 1.10). Replaces the deprecated DynamoDB lock table.
    # Writes a <key>.tflock object next to the state file; needs s3:PutObject/DeleteObject on it.
    use_lockfile = true
  }
}
