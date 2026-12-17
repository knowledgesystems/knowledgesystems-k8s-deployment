resource "aws_s3_bucket" "cellxgene_data_msk" {
  bucket = "cellxgene-data-msk"
  tags = {
    cdsi-app   = "cellxgene"
    cdsi-owner = "hweej@mskcc.org"
  }
}

# Static files the MSK portals serve behind their login. A sidecar in each
# portal pod mirrors the whole bucket into its Spring static location, so an
# object's key is its URL path: embeddings/<map>.json is served at
# /embeddings/<map>.json to anyone logged in to that portal. Read through
# the userServiceRoleMskStaticFilesReader role (clusters/cbioportal-prod/iam).
resource "aws_s3_bucket" "msk_static_files" {
  bucket = "msk-static-files"
}

resource "aws_s3_bucket_public_access_block" "msk_static_files" {
  bucket                  = aws_s3_bucket.msk_static_files.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Keeps a replaced or deleted file recoverable.
resource "aws_s3_bucket_versioning" "msk_static_files" {
  bucket = aws_s3_bucket.msk_static_files.id
  versioning_configuration {
    status = "Enabled"
  }
}

# Airflow metadata DB dumps (db/) and task logs (logs/) for prod Airflow.
# Written by the airflow-db-backup CronJob and Airflow remote logging, through
# the roles in clusters/cbioportal-prod/iam. Those roles can't delete objects;
# the lifecycle rules below are the only expiry.
resource "aws_s3_bucket" "airflow_backups" {
  bucket = "cbioportal-airflow-backups-666628074417"
}

resource "aws_s3_bucket_public_access_block" "airflow_backups" {
  bucket                  = aws_s3_bucket.airflow_backups.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "airflow_backups" {
  bucket = aws_s3_bucket.airflow_backups.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "airflow_backups" {
  bucket = aws_s3_bucket.airflow_backups.id

  rule {
    id     = "db-dumps"
    status = "Enabled"
    filter {
      prefix = "db/"
    }
    expiration {
      days = 90
    }
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
  }

  rule {
    id     = "task-logs"
    status = "Enabled"
    filter {
      prefix = "logs/"
    }
    expiration {
      days = 365
    }
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
  }
}
