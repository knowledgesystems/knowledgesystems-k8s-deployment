locals {
  account_id                     = data.aws_caller_identity.current.account_id
  account_region = var.aws_region
  cluster_name = var.cluster_name
  permissions_boundary_policy    = "AutomationOrUserServiceRolePermissions"
  cellxgene_s3_mountpoint_bucket = "cellxgene-data-msk"
  # Cross-account (203403084713) Service Catalog bucket. Requires a matching
  # bucket policy in 203403084713 naming this role as principal.
  databricks_s3_mountpoint_bucket = "sc-203403084713-pp-4rxlzd426npxu-bucket-kswubqqre3jr"
  import_studies_bucket = "cdsi-curation-unpublished"
  hgnc_studies_bucket = "cdsi-curation-hgnc"
  testing_studies_bucket = "cdsi-testing"
  msk_static_files_bucket = "msk-static-files"
  airflow_backups_bucket = "cbioportal-airflow-backups-666628074417"
}

data "aws_caller_identity" "current" {}

# S3 mountpoint policy
resource "aws_iam_policy" "userServicePolicyCellxgeneS3Mountpoint" {
  name        = "userServicePolicyCellxgeneS3Mountpoint"
  path        = "/"
  description = "Policy to allow S3 Mountpoint CSI cluster add-on to access S3 buckets"

  policy = jsonencode(
    {
      "Version" : "2012-10-17",
      "Statement" : [
        {
          "Sid" : "MountpointFullBucketAccess",
          "Effect" : "Allow",
          "Action" : [
            "s3:ListBucket"
          ],
          "Resource" : [
            "arn:aws:s3:::${local.cellxgene_s3_mountpoint_bucket}"
          ]
        },
        {
          "Sid" : "MountpointFullObjectAccess",
          "Effect" : "Allow",
          "Action" : [
            "s3:GetObject",
            "s3:PutObject",
            "s3:AbortMultipartUpload",
            "s3:DeleteObject"
          ],
          "Resource" : [
            "arn:aws:s3:::${local.cellxgene_s3_mountpoint_bucket}/*"
          ]
        }
      ]
    }
  )

  tags = {
    cdsi-owner = "hweej@mskcc.org"
    cdsi-app   = "cellxgene"
    cdsi-team  = "data-visualization"
  }
}

# S3 mountpoint role
resource "aws_iam_role" "userServiceRoleCellxgeneS3Mountpoint" {
  name = "userServiceRoleCellxgeneS3Mountpoint"

  assume_role_policy = jsonencode(
    {
      Version = "2012-10-17",
      Statement = [
        {
          Effect = "Allow"
          Action = "sts:AssumeRoleWithWebIdentity",
          Principal = {
            Federated = "arn:aws:iam::${local.account_id}:oidc-provider/${var.cluster_oidc_provider_arn}"
          },
          Condition = {
            StringEquals = {
              "${var.cluster_oidc_provider_arn}:aud" = "sts.amazonaws.com",
            }
          }
        }
      ]
    }
  )

  permissions_boundary = "arn:aws:iam::${local.account_id}:policy/${local.permissions_boundary_policy}"

  tags = {
    cdsi-owner = "hweej@mskcc.org"
    cdsi-app   = "cellxgene"
    cdsi-team  = "data-visualization"
  }
}

# S3 mountpoint policy attachment
resource "aws_iam_role_policy_attachment" "userServicePolicyAttachmentCellxgeneS3Mountpoint" {
  policy_arn = aws_iam_policy.userServicePolicyCellxgeneS3Mountpoint.arn
  role       = aws_iam_role.userServiceRoleCellxgeneS3Mountpoint.name
}

# ── Databricks S3 mountpoint ──────────────────────────────────────────
resource "aws_iam_policy" "userServicePolicyDatabricksS3Mountpoint" {
  name        = "userServicePolicyDatabricksS3Mountpoint"
  path        = "/"
  description = "Policy to allow S3 Mountpoint CSI cluster add-on read-only access to the cross-account Databricks S3 bucket"

  policy = jsonencode(
    {
      "Version" : "2012-10-17",
      "Statement" : [
        {
          "Sid" : "MountpointBucketList",
          "Effect" : "Allow",
          "Action" : [
            "s3:ListBucket"
          ],
          "Resource" : [
            "arn:aws:s3:::${local.databricks_s3_mountpoint_bucket}",
            "arn:aws:s3:::${local.import_studies_bucket}",
            "arn:aws:s3:::${local.hgnc_studies_bucket}",
            "arn:aws:s3:::${local.testing_studies_bucket}"
          ]
        },
        {
          "Sid" : "MountpointReadObjectAccess",
          "Effect" : "Allow",
          "Action" : [
            "s3:GetObject"
          ],
          "Resource" : [
            "arn:aws:s3:::${local.databricks_s3_mountpoint_bucket}/*",
            "arn:aws:s3:::${local.import_studies_bucket}/*",
            "arn:aws:s3:::${local.hgnc_studies_bucket}/*",
            "arn:aws:s3:::${local.testing_studies_bucket}/*"
          ]
        }
      ]
    }
  )

  tags = {
    cdsi-owner = "jamesko@mskcc.org"
    cdsi-app   = "cmo-pipelines"
    cdsi-team  = "data-visualization"
  }
}

resource "aws_iam_role" "userServiceRoleDatabricksS3Mountpoint" {
  name = "userServiceRoleDatabricksS3Mountpoint"

  assume_role_policy = jsonencode(
    {
      Version = "2012-10-17",
      Statement = [
        {
          Effect = "Allow"
          Action = "sts:AssumeRoleWithWebIdentity",
          Principal = {
            Federated = "arn:aws:iam::${local.account_id}:oidc-provider/${var.cluster_oidc_provider_arn}"
          },
          Condition = {
            StringEquals = {
              "${var.cluster_oidc_provider_arn}:aud" = "sts.amazonaws.com",
              "${var.cluster_oidc_provider_arn}:sub" = "system:serviceaccount:airflow:airflow-worker"
            }
          }
        }
      ]
    }
  )

  permissions_boundary = "arn:aws:iam::${local.account_id}:policy/${local.permissions_boundary_policy}"

  tags = {
    cdsi-owner = "jamesko@mskcc.org"
    cdsi-app   = "cmo-pipelines"
    cdsi-team  = "data-visualization"
  }
}

resource "aws_iam_role_policy_attachment" "userServicePolicyAttachmentDatabricksS3Mountpoint" {
  policy_arn = aws_iam_policy.userServicePolicyDatabricksS3Mountpoint.arn
  role       = aws_iam_role.userServiceRoleDatabricksS3Mountpoint.name
}

# ── MSK portal static files ───────────────────────────────────────────
# Read-only access to the msk-static-files bucket (shared/s3) for the sidecar
# that mirrors it into each MSK portal pod. Assumed through IRSA by the
# msk-static-files-reader ServiceAccount in the default namespace.
resource "aws_iam_policy" "userServicePolicyMskStaticFilesReader" {
  name        = "userServicePolicyMskStaticFilesReader"
  path        = "/"
  description = "Policy to allow the MSK portals to read the msk-static-files S3 bucket"

  policy = jsonencode(
    {
      "Version" : "2012-10-17",
      "Statement" : [
        {
          "Sid" : "MskStaticFilesList",
          "Effect" : "Allow",
          "Action" : [
            "s3:ListBucket"
          ],
          "Resource" : [
            "arn:aws:s3:::${local.msk_static_files_bucket}"
          ]
        },
        {
          "Sid" : "MskStaticFilesRead",
          "Effect" : "Allow",
          "Action" : [
            "s3:GetObject"
          ],
          "Resource" : [
            "arn:aws:s3:::${local.msk_static_files_bucket}/*"
          ]
        }
      ]
    }
  )
}

resource "aws_iam_role" "userServiceRoleMskStaticFilesReader" {
  name = "userServiceRoleMskStaticFilesReader"

  assume_role_policy = jsonencode(
    {
      Version = "2012-10-17",
      Statement = [
        {
          Effect = "Allow"
          Action = "sts:AssumeRoleWithWebIdentity",
          Principal = {
            Federated = "arn:aws:iam::${local.account_id}:oidc-provider/${var.cluster_oidc_provider_arn}"
          },
          Condition = {
            StringEquals = {
              "${var.cluster_oidc_provider_arn}:aud" = "sts.amazonaws.com",
              "${var.cluster_oidc_provider_arn}:sub" = "system:serviceaccount:default:msk-static-files-reader"
            }
          }
        }
      ]
    }
  )

  permissions_boundary = "arn:aws:iam::${local.account_id}:policy/${local.permissions_boundary_policy}"
}

resource "aws_iam_role_policy_attachment" "userServicePolicyAttachmentMskStaticFilesReader" {
  policy_arn = aws_iam_policy.userServicePolicyMskStaticFilesReader.arn
  role       = aws_iam_role.userServiceRoleMskStaticFilesReader.name
}

# ── Airflow backups ───────────────────────────────────────────────────
# Read/write, but no delete, on the airflow backups bucket (shared/s3), so a
# bad job can't remove backups; the bucket's lifecycle rules expire them.
# Used by the airflow-db-backup CronJob (DB dumps), the Airflow workers
# (remote task logs) and the webserver (reading task logs).
resource "aws_iam_policy" "userServicePolicyAirflowBackups" {
  name        = "userServicePolicyAirflowBackups"
  path        = "/"
  description = "Policy to allow prod Airflow to write and read its metadata DB dumps and task logs"

  policy = jsonencode(
    {
      "Version" : "2012-10-17",
      "Statement" : [
        {
          "Sid" : "AirflowBackupsList",
          "Effect" : "Allow",
          "Action" : [
            "s3:ListBucket"
          ],
          "Resource" : [
            "arn:aws:s3:::${local.airflow_backups_bucket}"
          ]
        },
        {
          "Sid" : "AirflowBackupsReadWrite",
          "Effect" : "Allow",
          "Action" : [
            "s3:GetObject",
            "s3:PutObject"
          ],
          "Resource" : [
            "arn:aws:s3:::${local.airflow_backups_bucket}/*"
          ]
        }
      ]
    }
  )
}

resource "aws_iam_role" "userServiceRoleAirflowBackups" {
  name = "userServiceRoleAirflowBackups"

  assume_role_policy = jsonencode(
    {
      Version = "2012-10-17",
      Statement = [
        {
          Effect = "Allow"
          Action = "sts:AssumeRoleWithWebIdentity",
          Principal = {
            Federated = "arn:aws:iam::${local.account_id}:oidc-provider/${var.cluster_oidc_provider_arn}"
          },
          Condition = {
            StringEquals = {
              "${var.cluster_oidc_provider_arn}:aud" = "sts.amazonaws.com",
              "${var.cluster_oidc_provider_arn}:sub" = [
                "system:serviceaccount:airflow:airflow-backup",
                "system:serviceaccount:airflow:airflow-webserver"
              ]
            }
          }
        }
      ]
    }
  )

  permissions_boundary = "arn:aws:iam::${local.account_id}:policy/${local.permissions_boundary_policy}"
}

resource "aws_iam_role_policy_attachment" "userServicePolicyAttachmentAirflowBackups" {
  policy_arn = aws_iam_policy.userServicePolicyAirflowBackups.arn
  role       = aws_iam_role.userServiceRoleAirflowBackups.name
}

# Workers already assume the Databricks mountpoint role; they also upload task logs.
resource "aws_iam_role_policy_attachment" "userServicePolicyAttachmentAirflowBackupsWorkers" {
  policy_arn = aws_iam_policy.userServicePolicyAirflowBackups.arn
  role       = aws_iam_role.userServiceRoleDatabricksS3Mountpoint.name
}
