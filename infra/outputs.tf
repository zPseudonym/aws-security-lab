output "vpc_id" {
  value = module.vpc.vpc_id
}

output "public_subnet_ids" {
  value = module.vpc.public_subnets
}

output "private_subnet_ids" {
  value = module.vpc.private_subnets
}

output "trail_name" {
  value = aws_cloudtrail.main.name
}

output "audit_bucket" {
  value = aws_s3_bucket.audit.id
}

output "db_public_ip" {
  value = aws_instance.db.public_ip
}

output "db_private_ip" {
  value = aws_instance.db.private_ip
}

output "backup_bucket" {
  value = aws_s3_bucket.backup.id
}

output "ssh_command" {
  value = "ssh -i ~/.ssh/aws-security-lab ubuntu@${aws_instance.db.public_ip}"
}

output "cluster_name" {
  value = module.eks.cluster_name
}

output "registry_url" {
  value = aws_ecr_repository.tasky.repository_url
}

output "kubeconfig_command" {
  value = "aws eks update-kubeconfig --region ${var.region} --name ${module.eks.cluster_name}"
}
