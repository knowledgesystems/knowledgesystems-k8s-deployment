// Authenticated scope portal reports, stored as <report-id>/<relative path>.
//
// Readers: nobody directly. The scope reports service (a service on the
// cbioportal-prod cluster, account 203403084713) checks a viewer's report
// access in Supabase and hands out short-lived presigned URLs signed with its
// own role, which this bucket policy lets read. Browsers then fetch the files
// straight from S3, so there's no size limit anywhere in the path.
// Writers: the engineer roles (both the SAML and the Identity Center one, see
// main.tf), who publish reports.
//
// Encryption is SSE-S3 on purpose, not a customer KMS key: a KMS key policy
// is what blocked the Identity Center engineer role on the portal bucket
// (PR #934), and a cross-account reader would need key-policy grants too.
resource "aws_s3_bucket" "reports" {
  bucket = "msk-scope-reports"
  tags = {
    cdsi-app = "scope-reports"
  }
}

resource "aws_s3_bucket_ownership_controls" "reports" {
  bucket = aws_s3_bucket.reports.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_public_access_block" "reports" {
  bucket                  = aws_s3_bucket.reports.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

// Keeps a replaced or deleted report file recoverable for 30 days.
resource "aws_s3_bucket_versioning" "reports" {
  bucket = aws_s3_bucket.reports.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "reports" {
  bucket = aws_s3_bucket.reports.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "reports" {
  bucket = aws_s3_bucket.reports.id

  rule {
    id     = "expire-old-versions"
    status = "Enabled"
    filter {
      prefix = ""
    }
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
  }

  rule {
    id     = "abort-incomplete-uploads"
    status = "Enabled"
    filter {
      prefix = ""
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  depends_on = [aws_s3_bucket_versioning.reports]
}

// The report viewer (a service worker on the portal's origin) fetches files
// from presigned URLs, including byte ranges for large files.
resource "aws_s3_bucket_cors_configuration" "reports" {
  bucket = aws_s3_bucket.reports.id
  cors_rule {
    allowed_methods = ["GET", "HEAD"]
    allowed_origins = var.reports_cors_origins
    allowed_headers = ["*"]
    expose_headers  = ["Content-Length", "Content-Type", "Content-Range", "Accept-Ranges", "ETag"]
    max_age_seconds = 3000
  }
}

data "aws_iam_policy_document" "reports" {
  statement {
    sid    = "ScopeReportsServiceRead"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = [var.reports_service_role_arn]
    }
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.reports.arn}/*"]
  }

  statement {
    sid    = "ScopeReportsServiceList"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = [var.reports_service_role_arn]
    }
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.reports.arn]
  }

  statement {
    sid    = "EngineersReadWriteObjects"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = local.engineer_role_arns
    }
    actions = [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject",
      "s3:AbortMultipartUpload",
      "s3:ListMultipartUploadParts",
    ]
    resources = ["${aws_s3_bucket.reports.arn}/*"]
  }

  statement {
    sid    = "EngineersList"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = local.engineer_role_arns
    }
    actions   = ["s3:ListBucket", "s3:ListBucketMultipartUploads"]
    resources = [aws_s3_bucket.reports.arn]
  }

  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.reports.arn, "${aws_s3_bucket.reports.arn}/*"]
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "reports" {
  bucket = aws_s3_bucket.reports.id
  policy = data.aws_iam_policy_document.reports.json

  // The public access block must exist first, or a policy naming "*" (the TLS
  // deny) can be rejected while the block is still being applied.
  depends_on = [aws_s3_bucket_public_access_block.reports]
}
