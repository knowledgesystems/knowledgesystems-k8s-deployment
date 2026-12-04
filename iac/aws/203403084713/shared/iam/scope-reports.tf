# ── Scope portal reports gatekeeper ───────────────────────────────────
# The gatekeeper runs on the cbioportal-prod cluster (namespace cell-explorer,
# ServiceAccount scope-reports-gatekeeper). It checks a viewer's report access
# and hands out short-lived presigned URLs signed with this role, so browsers
# read report files straight from S3. The msk-scope-reports bucket lives in the
# scope account (890742576217, iac/aws/890742576217/shared/s3/reports.tf), whose
# bucket policy grants this role read access.
#
# This lives here rather than in clusters/cbioportal-prod/iam because that root
# needs a Terraform Cloud login (it pulls app.terraform.io/mskcc/hyc-eks). The
# cluster's OIDC provider is looked up by cluster name instead of being passed
# in; if the cluster is rebuilt under a new name, update SCOPE_REPORTS_CLUSTER_NAME.

data "aws_eks_cluster" "scope_reports" {
  name = var.SCOPE_REPORTS_CLUSTER_NAME
}

locals {
  scope_reports_oidc_provider = trimprefix(data.aws_eks_cluster.scope_reports.identity[0].oidc[0].issuer, "https://")
}

resource "aws_iam_policy" "userServicePolicyScopeReportsGatekeeper" {
  name        = "userServicePolicyScopeReportsGatekeeper"
  path        = "/"
  description = "Policy to allow the scope reports gatekeeper to read the msk-scope-reports bucket in the scope account"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ScopeReportsList"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = ["arn:aws:s3:::${var.SCOPE_REPORTS_BUCKET_NAME}"]
      },
      {
        Sid      = "ScopeReportsRead"
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = ["arn:aws:s3:::${var.SCOPE_REPORTS_BUCKET_NAME}/*"]
      }
    ]
  })

  tags = {
    cdsi-owner = "hweej@mskcc.org"
    cdsi-app   = "scope-reports"
  }
}

resource "aws_iam_role" "userServiceRoleScopeReportsGatekeeper" {
  name        = "userServiceRoleScopeReportsGatekeeper"
  description = "Role the scope reports gatekeeper assumes through IRSA to presign report file URLs"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = "sts:AssumeRoleWithWebIdentity"
        Principal = {
          Federated = "arn:aws:iam::${local.account_id}:oidc-provider/${local.scope_reports_oidc_provider}"
        }
        Condition = {
          StringEquals = {
            "${local.scope_reports_oidc_provider}:aud" = "sts.amazonaws.com"
            "${local.scope_reports_oidc_provider}:sub" = "system:serviceaccount:cell-explorer:scope-reports-gatekeeper"
          }
        }
      }
    ]
  })

  permissions_boundary = "arn:aws:iam::${local.account_id}:policy/${local.permissions_boundary_policy}"

  tags = {
    cdsi-owner = "hweej@mskcc.org"
    cdsi-app   = "scope-reports"
  }
}

resource "aws_iam_role_policy_attachment" "userServicePolicyAttachmentScopeReportsGatekeeper" {
  role       = aws_iam_role.userServiceRoleScopeReportsGatekeeper.name
  policy_arn = aws_iam_policy.userServicePolicyScopeReportsGatekeeper.arn
}

output "scope_reports_gatekeeper_role_arn" {
  value       = aws_iam_role.userServiceRoleScopeReportsGatekeeper.arn
  description = "ARN of the IAM Role the scope reports gatekeeper uses to read the msk-scope-reports bucket"
}
