# One-off adoption of an access entry that was created by hand on folio-jenkins-agents (2026-12-08),
# because that cluster had been applied with admin_users="" and had no usable admins.
# local.admin_access_entries now manages it. Without this import, the next apply would fail with
# ResourceInUseException ("access entry already exists").
# Import blocks for addresses already in state are no-ops. Remove this file after the next
# successful apply of the folio-jenkins-agents workspace.
locals {
  manual_access_entry_imports = terraform.workspace == "folio-jenkins-agents" ? {
    eldiiarduishenaliev = "arn:aws:iam::732722833398:user/eldiiarduishenaliev"
  } : {}
}

import {
  for_each = local.manual_access_entry_imports
  to       = module.eks_cluster.aws_eks_access_entry.this[each.key]
  id       = "${terraform.workspace}:${each.value}"
}

import {
  for_each = local.manual_access_entry_imports
  to       = module.eks_cluster.aws_eks_access_policy_association.this["${each.key}_cluster_admin"]
  id       = "${terraform.workspace}#${each.value}#arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
}
