output "release" {
  description = "DockerSource tag and image digests resolved from the ECR repositories during planning."
  value = var.release_tag == null ? null : {
    tag     = var.release_tag
    digests = { for image, release in data.aws_ecr_image.release : image => release.image_digest }
  }
}
