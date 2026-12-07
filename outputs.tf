output "alb_dns_name" {
  value = module.alb.dns_name
}

output "management_public_ip" {
  value = aws_instance.management.public_ip
}