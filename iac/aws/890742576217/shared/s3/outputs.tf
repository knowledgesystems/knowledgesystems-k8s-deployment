output "reports_bucket_name" {
  value       = aws_s3_bucket.reports.bucket
  description = "Bucket holding the authenticated scope portal reports"
}

output "reports_bucket_arn" {
  value       = aws_s3_bucket.reports.arn
  description = "ARN of the bucket holding the authenticated scope portal reports"
}
