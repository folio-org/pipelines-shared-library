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
