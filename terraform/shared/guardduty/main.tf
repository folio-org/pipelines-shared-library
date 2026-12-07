data "aws_caller_identity" "current" {}

locals {
  findings_event_bus_arn = "arn:aws:events:${var.findings_region}:${data.aws_caller_identity.current.account_id}:event-bus/default"
}

resource "aws_guardduty_detector" "this" {
  enable                       = true
  finding_publishing_frequency = "SIX_HOURS"
  tags                         = var.tags
}

resource "aws_guardduty_detector_feature" "this" {
  for_each    = var.detector_features
  detector_id = aws_guardduty_detector.this.id
  name        = each.value
  status      = "ENABLED"
}

resource "aws_guardduty_detector_feature" "runtime_monitoring" {
  detector_id = aws_guardduty_detector.this.id
  name        = "RUNTIME_MONITORING"
  status      = "ENABLED"

  additional_configuration {
    name   = "EC2_AGENT_MANAGEMENT"
    status = "ENABLED"
  }

  additional_configuration {
    name   = "EKS_ADDON_MANAGEMENT"
    status = "ENABLED"
  }

  additional_configuration {
    name   = "ECS_FARGATE_AGENT_MANAGEMENT"
    status = "DISABLED"
  }
}

resource "aws_cloudwatch_event_rule" "findings" {
  name        = "guardduty-findings-to-${var.findings_region}"
  description = "Forward GuardDuty findings to the ${var.findings_region} default event bus"
  event_pattern = jsonencode({
    source        = ["aws.guardduty"]
    "detail-type" = ["GuardDuty Finding"]
  })
  tags = var.tags
}

resource "aws_cloudwatch_event_target" "findings" {
  rule     = aws_cloudwatch_event_rule.findings.name
  arn      = local.findings_event_bus_arn
  role_arn = aws_iam_role.findings_forwarder.arn
}

data "aws_iam_policy_document" "events_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "put_events" {
  statement {
    actions   = ["events:PutEvents"]
    resources = [local.findings_event_bus_arn]
  }
}

resource "aws_iam_role" "findings_forwarder" {
  name               = "guardduty-findings-forwarder-${var.aws_region}"
  assume_role_policy = data.aws_iam_policy_document.events_assume_role.json
  tags               = var.tags
}

resource "aws_iam_role_policy" "findings_forwarder" {
  name   = "put-events-${var.findings_region}"
  role   = aws_iam_role.findings_forwarder.id
  policy = data.aws_iam_policy_document.put_events.json
}

resource "aws_guardduty_filter" "jenkins_agents_buildah" {
  name        = "jenkins-agents-buildah-fileless-exec"
  description = "buildah in werf runs its chroot helpers from memfd during Jenkins image builds"
  detector_id = aws_guardduty_detector.this.id
  action      = "ARCHIVE"
  rank        = 1
  tags        = var.tags

  finding_criteria {
    criterion {
      field  = "type"
      equals = ["DefenseEvasion:Runtime/FilelessExecution"]
    }
    criterion {
      field  = "resource.kubernetesDetails.kubernetesWorkloadDetails.namespace"
      equals = ["jenkins-agents"]
    }
    criterion {
      field  = "resource.kubernetesDetails.kubernetesWorkloadDetails.containers.image"
      equals = ["ghcr.io/werf/werf:2-stable"]
    }
    criterion {
      field  = "service.runtimeDetails.process.executablePath"
      equals = ["memfd:buildah-chroot-exec", "memfd:buildah-chroot-runtime"]
    }
  }
}

resource "aws_guardduty_filter" "rancher_cattle_unauthenticated" {
  name        = "rancher-cattle-unauthenticated-binding"
  description = "Rancher agent binds system:unauthenticated to the cattle-unauthenticated UI settings role"
  detector_id = aws_guardduty_detector.this.id
  action      = "ARCHIVE"
  rank        = 2
  tags        = var.tags

  finding_criteria {
    criterion {
      field  = "type"
      equals = ["Policy:Kubernetes/AnonymousAccessGranted"]
    }
    criterion {
      field  = "resource.kubernetesDetails.kubernetesUserDetails.username"
      equals = ["system:serviceaccount:cattle-system:cattle"]
    }
    criterion {
      field  = "service.action.kubernetesApiCallAction.requestUri"
      equals = ["/apis/rbac.authorization.k8s.io/v1/clusterrolebindings"]
    }
  }
}
