terraform {
  backend "s3" {
    bucket               = "folio-terraform"
    region               = "us-east-1"
    key                  = "far/v2/terraform.tfstate"
    workspace_key_prefix = "far/v2/workspaces"
    use_lockfile         = true
  }
}
