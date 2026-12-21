output "release" {
  description = "DockerSource tags and image digests resolved from ECR during planning."
  value = var.release_tags == null ? null : {
    tags    = var.release_tags
    digests = { for image, release in data.aws_ecr_image.release : image => release.image_digest }
  }
}
