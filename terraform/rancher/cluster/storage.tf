# Default StorageClass.
#
# The EKS 1.37 clusters built by this stack come with a "gp2" StorageClass that is NOT marked as the default, so a
# PersistentVolumeClaim without storageClassName (for example the Elasticsearch volumeClaimTemplate in logging.tf)
# stays Pending forever:
#   "no persistent volumes available for this claim and no storage class is set"
# and the Helm install of the chart times out.
#
# The default is an encrypted gp3 class on the EBS CSI driver (the aws-ebs-csi-driver add-on in eks.tf), NOT the
# built-in gp2 class: gp2 has no "encrypted" parameter, and EBS encryption by default is off in this account, so PVs
# provisioned through gp2 would be unencrypted. StorageClass parameters are immutable, so the existing gp2 class
# cannot be patched to fix that; a new class is needed.
#
# "encrypted" without "kmsKeyId" uses the AWS managed key aws/ebs. That key's policy already allows the EBS CSI
# controller, so the IRSA role in iam.tf needs no extra KMS permissions. If this is ever switched to a customer
# managed key, add its ARN to "ebs_csi_kms_cmk_ids" on module.ebs_csi_irsa_role.

# Make sure gp2 is NOT a default, otherwise two default classes exist and which one wins is unspecified for older
# clients. folio-edev had gp2 annotated by hand on 2026-12-04 (kubectl annotate sc gp2 ...is-default-class=true),
# so this must set the value explicitly rather than just omit it. `force` lets Terraform take over the field from
# kubectl instead of failing with a field-ownership conflict.
# Assumes the "gp2" StorageClass exists, which is the case for these EKS clusters; the apply fails with "not found"
# otherwise, which is preferable to silently leaving the cluster in an unknown default-class state.
resource "kubernetes_annotations" "gp2_not_default_storage_class" {
  depends_on = [module.eks_cluster.eks_managed_node_groups]

  api_version = "storage.k8s.io/v1"
  kind        = "StorageClass"
  force       = true

  metadata {
    name = "gp2"
  }

  annotations = {
    "storageclass.kubernetes.io/is-default-class" = "false"
  }
}

resource "kubernetes_storage_class_v1" "gp3" {
  depends_on = [
    module.eks_cluster.eks_managed_node_groups,
    kubernetes_annotations.gp2_not_default_storage_class
  ]

  metadata {
    name = "gp3"
    annotations = {
      "storageclass.kubernetes.io/is-default-class" = "true"
    }
  }

  storage_provisioner = "ebs.csi.aws.com"
  # Delete matches the gp2 class; these are dev/test environments and the data is rebuilt, not restored.
  reclaim_policy = "Delete"
  # Provision in the AZ where the pod is scheduled; Immediate would pin the volume to a random AZ.
  volume_binding_mode    = "WaitForFirstConsumer"
  allow_volume_expansion = true

  parameters = {
    type      = "gp3"
    encrypted = "true"
    fsType    = "ext4"
  }
}
