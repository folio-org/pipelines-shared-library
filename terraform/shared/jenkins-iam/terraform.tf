terraform {
  backend "s3" {
    bucket         = "folio-terraform"
    region         = "us-east-1"
    key            = "folio-shared/folio-jenkins-iam/terraform.tfstate"
    use_lockfile   = true
    # dynamodb_table = "folio-terraform-lock"
  }
}
