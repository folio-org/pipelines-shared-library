# Default StorageClass.
#
# The EKS 1.37 clusters built by this stack come with a "gp2" StorageClass that is NOT marked as the default, so a
# PersistentVolumeClaim without storageClassName (for example the Elasticsearch volumeClaimTemplate in logging.tf)
# stays Pending forever:
#   "no persistent volumes available for this claim and no storage class is set"
# and the Helm install of the chart times out. Marking gp2 as the default fixes every chart that does not name a class.
#
# This was first applied by hand on folio-edev (2026-12-04) with
#   kubectl annotate sc gp2 storageclass.kubernetes.io/is-default-class=true
# `force` lets Terraform take over the field from kubectl instead of failing with a field-ownership conflict.
#
# Assumes the "gp2" StorageClass exists in the cluster, which is the case for these EKS clusters; the apply fails
# with "not found" otherwise, which is preferable to silently leaving the cluster without a default.
resource "kubernetes_annotations" "gp2_default_storage_class" {
  depends_on = [module.eks_cluster.eks_managed_node_groups]

  api_version = "storage.k8s.io/v1"
  kind        = "StorageClass"
  force       = true

  metadata {
    name = "gp2"
  }

  annotations = {
    "storageclass.kubernetes.io/is-default-class" = "true"
  }
}
