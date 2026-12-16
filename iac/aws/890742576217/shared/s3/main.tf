// Engineers reach this account through two different roles: mskEngineerUser
// (PingFed SAML) and the IAM Identity Center "mskEngineer" permission-set role.
// The Identity Center role name ends in a generated suffix, so it is looked up
// instead of hard-coded; a re-provisioned permission set is picked up on the
// next apply.
data "aws_iam_roles" "engineer" {
  name_regex = "^mskEngineerUser$|^AWSReservedSSO_mskEngineer_.*"
}

locals {
  engineer_role_arns = sort(tolist(data.aws_iam_roles.engineer.arns))
}

module "mskscope_portal_bucket" {
  source           = "git@github.com:MSK-Staging/terraform-aws-hyc-akamai-s3-website.git?ref=0.2.0"
  bucket_prefix    = var.bucket_prefix
  tags             = var.tags
  org_readers      = concat([for arn in local.engineer_role_arns : { arn = arn }], var.org_readers)
  org_writers      = concat(local.engineer_role_arns, var.org_writers)
  akamai_user_arns = var.akamai_user_arns
  force_destroy    = var.force_destroy
}

// Scope Portal
resource "aws_s3_bucket" "scope_portal_bucket" {
  bucket_prefix = "tf-scope-portal-"
  tags = {
    cdsi-app = "scope-portal"
  }
}

resource "aws_s3_bucket" "scope_log_bucket" {
  bucket_prefix = "tf-scope-logs-"
  tags = {
    cdsi-app = "scope-logs"
  }
}

resource "aws_s3_bucket" "scope_data" {
  bucket_prefix = "tf-scope-data-"
  tags = {
    cdsi-app = "scope-data"
  }
}

resource "aws_s3_bucket" "scope_data_staging" {
  bucket_prefix = "tf-scope-data-staging-"
  tags = {
    cdsi-app = "scope-data-staging"
  }
}

resource "aws_s3_bucket" "scope_workflows" {
  bucket_prefix = "tf-scope-workflows-"
  tags = {
    cdsi-app = "scope-workflows"
  }
}
