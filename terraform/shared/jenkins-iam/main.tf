data "aws_caller_identity" "current" {}

# Programmatic-only identity used by the Jenkins credential 'aws-jenkins-service-user'.
# Console access is deliberately absent: no aws_iam_user_login_profile resource exists in this stack, and none
# must be added. Access keys are NOT created here either, because the secret would end up in Terraform state.
# Create the key out of band (see README.md) and store it in Jenkins.
resource "aws_iam_user" "jenkins" {
  name          = var.user_name
  path          = "/"
  force_destroy = false

  tags = merge(var.tags, { Name = var.user_name })

  # Operators tag the user with the id of the access key stored in Jenkins (for example
  # AKIA...=JenkinsToAWS) to know which key is in use. Terraform must not strip those tags.
  lifecycle {
    ignore_changes = [tags, tags_all]
  }
}

data "aws_iam_policy_document" "trust" {
  statement {
    sid     = "AllowJenkinsServiceUser"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "AWS"
      identifiers = [aws_iam_user.jenkins.arn]
    }
  }
}

resource "aws_iam_role" "provisioner" {
  name        = var.role_name
  path        = "/"
  description = "Permissions required by the Jenkins createAwsEksCluster pipeline (terraform/rancher/cluster)"

  assume_role_policy = data.aws_iam_policy_document.trust.json

  # A plan -> manual approval (up to 30 min) -> apply cycle plus Rancher sync (60 min timeout) outlives the
  # default 1 h session, so allow 4 h for callers that assume the role.
  max_session_duration = 14400

  tags = merge(var.tags, { Name = var.role_name })
}

resource "aws_iam_role_policy_attachment" "provisioner" {
  for_each = local.managed_policies

  role       = aws_iam_role.provisioner.name
  policy_arn = aws_iam_policy.this[each.key].arn
}

# The pipeline hands the user's static keys straight to Terraform (and to the Rancher cloud credential) and never
# calls sts:AssumeRole, so the user needs the same permissions directly until the Jenkinsfile assumes the role.
resource "aws_iam_user_policy_attachment" "jenkins" {
  for_each = var.attach_policies_to_user ? local.managed_policies : {}

  user       = aws_iam_user.jenkins.name
  policy_arn = aws_iam_policy.this[each.key].arn
}
