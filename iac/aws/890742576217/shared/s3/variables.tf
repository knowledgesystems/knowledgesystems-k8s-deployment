variable "AWS_PROFILE" {
  description = "AWS cli profile"
  type        = string
  default     = "default"
}

variable "AWS_REGION" {
  description = "AWS cli region"
  type        = string
  default     = "us-east-1"
}

variable "AWS_DEFAULT_TAGS" {
  description = "Set of default tags that get added to all resources"
  type        = map(string)
  default = {
    cdsi-owner = "hweej@mskcc.org"
    cdsi-app   = "scope-portal"
    cdsi-team  = "data-visualization"
  }
}

variable "bucket_prefix" {
  type        = string
  description = "The name prefix used for creating a globally unique bucket name."
  nullable    = false
  default     = "msk-scope-portal-bucket"

  validation {
    condition     = length(var.bucket_prefix) <= 36 && can(regex("^[a-z0-9][a-z0-9.-]+", var.bucket_prefix)) && !can(regex("\\.\\.", var.bucket_prefix))
    error_message = "The bucket_prefix must 36 characeters or less and match the regular expression: /^[a-z0-9][a-z0-9.-]+/"
  }
}

variable "force_destroy" {
  type        = bool
  description = "Boolean that indicates all objects (including any locked objects) should be deleted from the bucket when the bucket is destroyed so that the bucket can be destroyed without error. These objects are not recoverable."
  default     = false
  nullable    = false
}

variable "org_readers" {
  type = list(object({
    arn = string,
  }))
  description = "Additional principals within the MSKCC AWS Organization who have read permissions on the bucket. The engineer roles are always included (see main.tf)."
  default     = []
  nullable    = false
}

variable "org_writers" {
  type        = list(string)
  description = "Additional principals within the MSKCC AWS Organization who have write permissions on the bucket. The engineer roles are always included (see main.tf)."
  default     = []
  nullable    = false
}

variable "akamai_user_arns" {
  type        = list(string)
  description = "IAM users Akamai uses to read the bucket. Overrides the module default, which also lists arn:aws:iam::202144548227:user/AkamaiUser; that user no longer exists and AWS rejects policies naming it."
  default     = ["arn:aws:iam::797213376769:user/AkamaiUser"]
  nullable    = false
}

variable "external_writers" {
  description = "Principals outside the MSKCC AWS Organization who have write permissions on the bucket."
  type = list(object({
    account_id  = string,
    external_id = string,
  }))
  default = []
}

variable "tags" {
  type        = map(string)
  description = "Additional tags to add to the S3 bucket. By default, the module will add application-id, application, cost-center, env, service, version, and owner-email"
  default     = {}
  nullable    = false
}

variable "classification" {
  type        = string
  description = "The data classification of objects stored in this bucket."
  nullable    = false
  default     = "restricted"

  validation {
    condition = contains([
      "protected",
      "confidential",
      "restricted",
      "public",
      ],
    var.classification)
    error_message = "The classificaiton must be one of: (protected|confidential|restricted|public))"
  }
}


variable "reports_gatekeeper_role_arn" {
  type        = string
  description = "IAM role (cluster account 203403084713) the scope reports gatekeeper uses to presign report file URLs. Defined in iac/aws/203403084713/shared/iam/scope-reports.tf."
  default     = "arn:aws:iam::203403084713:role/userServiceRoleScopeReportsGatekeeper"
  nullable    = false
}

variable "reports_cors_origins" {
  type        = list(string)
  description = "Origins whose pages may fetch report files from the reports bucket (the scope portal, and local dev)."
  default     = ["https://scope.mskcc.org", "http://localhost:8084"]
  nullable    = false
}
