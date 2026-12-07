terraform {
  backend "s3" {
    bucket               = "folio-terraform"
    region               = "us-east-1"
    workspace_key_prefix = "folio-rancher/projects"
    key                  = "terraform.tfstate"
    use_lockfile         = true
    # dynamodb_table       = "folio-terraform-lock"
  }
}
