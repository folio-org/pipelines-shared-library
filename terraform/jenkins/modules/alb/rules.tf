locals {
  github_webhook_paths = ["/github-webhook", "/github-webhook/*"]
}

resource "aws_lb_listener_rule" "block_cli" {
  listener_arn = aws_lb_listener.https.arn
  priority     = 10

  action {
    type = "fixed-response"
    fixed_response {
      content_type = "text/plain"
      message_body = "Forbidden"
      status_code  = "403"
    }
  }

  condition {
    path_pattern {
      values = ["/cli", "/cli/*"]
    }
  }
}

# An ALB rule allows at most 5 condition values: 2 paths + up to 3 CIDRs per rule
resource "aws_lb_listener_rule" "github_webhook_allow" {
  for_each     = { for i, cidrs in chunklist(var.github_hook_cidrs, 3) : i => cidrs }
  listener_arn = aws_lb_listener.https.arn
  priority     = 20 + each.key

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.this.arn
  }

  condition {
    path_pattern {
      values = local.github_webhook_paths
    }
  }

  condition {
    source_ip {
      values = each.value
    }
  }
}

resource "aws_lb_listener_rule" "github_webhook_deny" {
  listener_arn = aws_lb_listener.https.arn
  priority     = 40

  action {
    type = "fixed-response"
    fixed_response {
      content_type = "text/plain"
      message_body = "Forbidden"
      status_code  = "403"
    }
  }

  condition {
    path_pattern {
      values = local.github_webhook_paths
    }
  }
}
